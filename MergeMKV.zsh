#!/usr/bin/env zsh

usage() {
    cat <<'EOF'
Usage: MergeMKV.zsh -p|--path <directory or search term> [options]

Options:
  -p, --path <value>       Directory or filename terms to search (required)
  -s, --subs <name>        Exact subtitle track name to mark as default
  -a, --audio <language>   Audio language tag to mark as default
  -l, --lang <tag>         Language tag for undefined subtitle tracks
  --del-sub, --DelSubs     Remove all subtitle tracks
  -m, --mkvmerge-args <args>
                           Extra arguments passed to mkvmerge
  -h, --help               Show this help
EOF
}

path_value=''
subs=''
audio=''
lang=''
del_subs=false
mkvmerge_args=''

while (($#)); do
    case "$1" in
        -p|--path|-Path)
            [[ $# -ge 2 ]] || { print -u2 "Missing value for $1"; exit 2; }
            path_value=$2
            shift 2
            ;;
        -s|--subs|-Subs)
            [[ $# -ge 2 ]] || { print -u2 "Missing value for $1"; exit 2; }
            subs=$2
            shift 2
            ;;
        -a|--audio|-Audio)
            [[ $# -ge 2 ]] || { print -u2 "Missing value for $1"; exit 2; }
            audio=$2
            shift 2
            ;;
        -l|--lang|-Lang)
            [[ $# -ge 2 ]] || { print -u2 "Missing value for $1"; exit 2; }
            lang=$2
            shift 2
            ;;
        --del-sub|--DelSubs|-DelSubs)
            del_subs=true
            shift
            ;;
        -m|--mkvmerge-args|-MKVMergeArgs)
            [[ $# -ge 2 ]] || { print -u2 "Missing value for $1"; exit 2; }
            mkvmerge_args=$2
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            if [[ -z "$path_value" ]]; then
                path_value=$1
            else
                print -u2 "Unknown argument: $1"
                usage
                exit 2
            fi
            shift
            ;;
    esac
done

if [[ -z "$path_value" ]]; then
    print -u2 'A path or search term is required.'
    usage
    exit 2
fi

for command_name in mkvmerge jq ffmpeg ffprobe; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        print -u2 "Required command not found: $command_name"
        exit 1
    fi
done

search_root=.
search_terms=()
if [[ -d "$path_value" ]]; then
    search_root=$path_value
else
    search_terms=(${=path_value})
fi

print 'Searching files, this may take a second...'

files=()
while IFS= read -r -d '' file; do
    basename=${file:t}
    [[ "$basename" == *-NEW.* ]] && continue

    matched=true
    lower_file=${(L)file}
    for term in "${search_terms[@]}"; do
        lower_term=${(L)term}
        [[ "$lower_file" == *"$lower_term"* ]] || matched=false
    done
    [[ "$matched" == true ]] && files+=("$file")
done < <(
    find "$search_root" -type f \
        \( -iname '*.mkv' -o -iname '*.mp4' \) \
        -print0
)

file_count=${#files[@]}
if (( file_count == 0 )); then
    print 'No matching MKV or MP4 files found.'
    exit 0
fi

index=0
for input_file in "${files[@]}"; do
    (( index++ ))
    progress=$(( index * 100 / file_count ))
    print -n "\rFile $index of $file_count - Total queue ${progress}%"

    dir=${input_file:h}
    basename=${input_file:t}
    stem=${basename:r}
    extension=.${basename:e}
    output_file="${dir}/${stem}-NEW${extension}"
    merge_args=()
    contains_subs=false

    if [[ "$del_subs" == true ]]; then
        merge_args+=(-S)
    fi

    if [[ -n "$mkvmerge_args" ]]; then
        merge_args+=("${(@z)mkvmerge_args}")
    fi

    [[ -e "$output_file" ]] && rm -f -- "$output_file"

    if [[ "${(L)extension}" == '.mp4' ]]; then
        if [[ "$del_subs" != true ]]; then
            continue
        fi
        if ffprobe "$input_file" -v error -select_streams s:0 \
            -show_entries stream=codec_type \
            -of default=noprint_wrappers=1:nokey=1 2>/dev/null |
            grep -q .; then
            contains_subs=true
        fi
    else
        json=$(mkvmerge -J "$input_file" 2>/dev/null)
        if (( $? != 0 )) || [[ -z "$json" ]]; then
            print "\nCould not inspect $basename with mkvmerge."
            continue
        fi

        while IFS=$'\t' read -r track_id track_type track_name track_lang; do
            if [[ -n "$audio" && "$track_type" == 'audio' ]]; then
                if [[ "$track_lang" == *"$audio"* ]]; then
                    merge_args+=("--default-track-flag" "${track_id}:yes")
                else
                    merge_args+=("--default-track-flag" "${track_id}:no")
                fi
            elif [[ "$track_type" == 'subtitles' ]]; then
                if [[ "$del_subs" != true ]]; then
                    if [[ "$track_lang" == 'und' && -n "$lang" ]]; then
                        merge_args+=("--language" "${track_id}:$lang")
                    fi
                    if [[ -n "$subs" && "$track_name" == "$subs" ]]; then
                        contains_subs=true
                        merge_args+=("--default-track-flag" "${track_id}:yes")
                    else
                        merge_args+=("--default-track-flag" "${track_id}:no")
                    fi
                else
                    contains_subs=true
                fi
            fi
        done < <(
            print -r -- "$json" | jq -r '
                .tracks[]? |
                [(.id // 0),
                 (.type // ""),
                 (.properties.track_name // ""),
                 (.properties.language // "und")] |
                @tsv
            '
        )
    fi

    if [[ "$contains_subs" == true || -n "$subs" || -n "$audio" ]]; then
        if [[ "$del_subs" == true ]]; then
            if [[ "${(L)extension}" == '.mp4' ]]; then
                print "\nYeeting subs on $basename with ffmpeg: -c:a copy -c:v copy -sn"
                ffmpeg -nostdin -i "$input_file" -map_metadata 0 -c:a copy -c:v copy -sn "$output_file"
            else
                print "\nYeeting subs on $basename"
                mkvmerge "${merge_args[@]}" "$input_file" -o "$output_file"
            fi
        else
            print "\nStarting merge on $basename"
            mkvmerge "${merge_args[@]}" "$input_file" -o "$output_file"
        fi
        merge_status=$?

        if (( merge_status == 0 )); then
            rm -f -- "$input_file"
            mv -- "$output_file" "$input_file"
        else
            print "\nmkvmerge/ffmpeg encountered an error, deleting ${stem}-NEW${extension}"
            [[ -e "$output_file" ]] && rm -f -- "$output_file"
        fi
    fi
done

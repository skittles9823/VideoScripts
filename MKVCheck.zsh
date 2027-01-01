#!/usr/bin/env zsh

usage() {
    cat <<'EOF'
Usage: MKVCheck.zsh -p|--path <directory or search term>

Options:
  -p, --path <value>  Directory or filename terms to search (required)
  -h, --help          Show this help
EOF
}

path_value=''

while (($#)); do
    case "$1" in
        -p|--path|-Path)
            [[ $# -ge 2 ]] || { print -u2 "Missing value for $1"; exit 2; }
            path_value=$2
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

for command_name in mkvmerge jq; do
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

script_dir=${0:A:h}
csv_file="${script_dir}/MKVCheck.csv"
print 'Filename,Track ID,Name,Language,Type' > "$csv_file"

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
    find "$search_root" -type f -iname '*.mkv' -print0
)

file_count=${#files[@]}
if (( file_count == 0 )); then
    print 'No matching MKV files found.'
    cat "$csv_file"
    exit 0
fi

index=0
for input_file in "${files[@]}"; do
    (( index++ ))
    progress=$(( index * 100 / file_count ))
    print -n "\rFile $index of $file_count - Total queue ${progress}%"

    basename=${input_file:t}
    json=$(mkvmerge -J "$input_file" 2>/dev/null)
    if (( $? != 0 )) || [[ -z "$json" ]]; then
        print "\nCould not inspect $basename with mkvmerge."
        continue
    fi

    print -r -- "$json" | jq -r --arg filename "$basename" '
        .tracks[]? |
        select(.type != "video") |
        [$filename,
         (.id // ""),
         (.properties.track_name // ""),
         (.properties.language // ""),
         (.type // "")] |
        @csv
    ' >> "$csv_file"
done

print
cat "$csv_file"

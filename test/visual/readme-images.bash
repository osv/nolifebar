# Sourced by run.bash. Cuts a panel screenshot into stacked rows for README.md:
# GitHub shrinks a 2560 px wide strip until its text cannot be read.

readme_max_width=1000
readme_row_gap=6
# The narrowest run of empty columns that separates two blocks. lemonbar puts
# three spaces between blocks and at most 19 px inside one.
declare -A readme_block_gap=([dzen2]=9 [lemonbar]=20)

# Sets starts and ends to the runs of columns that differ from the background.
readme_columns() { # image width height background
    local x=0 inside=0 value
    local -a values
    mapfile -t values < <(magick "$1" -alpha off -fill black +opaque "$4" -fill white -opaque "$4" \
        -negate -scale "$2x1!" -depth 8 gray:- | od -An -v -tu1 -w1)
    starts=() ends=()
    ((${#values[@]} == $2)) || return 1
    for value in "${values[@]}"; do
        if ((value && !inside)); then starts+=("$x"); inside=1
        elif ((!value && inside)); then ends+=("$((x - 1))"); inside=0; fi
        ((x++))
    done
    ((!inside)) || ends+=("$((x - 1))")
    ((${#starts[@]}))
}

# Writes all non-background columns of an image side by side, without the others.
readme_content() { # image height background output
    local width i
    local -a starts ends crops=()
    width=$(magick "$1" -format %w info:) && readme_columns "$1" "$width" "$2" "$3" || return 1
    for i in "${!starts[@]}"; do
        crops+=('(' "$1" -crop "$((ends[i] - starts[i] + 1))x$2+${starts[i]}+0" +repage ')')
    done
    magick "${crops[@]}" +append "$4"
}

readme_image() { # program screenshot output temporary-directory
    local min=${readme_block_gap[$1]:-} source=$2 output=$3 tmp=$4/readme
    local background width height margin i gap middle=-1 widest=0 first cut row_width=0
    local -a starts ends rows=() files=() parts=()
    [[ -n $min ]] || { echo "readme-images: unknown program $1" >&2; return 1; }
    rm -rf -- "${tmp:?}" && mkdir -p "$tmp" || return 1
    read -r width background < <(magick "$source" -format '%w #%[hex:p{0,0}]\n' info:) || return 1
    # The screen below the panel is black.
    height=$(magick "$source" -crop 1x0+0+0 +repage -depth 8 txt:- |
        awk -v colour="${background:0:7}" 'NR > 1 { if (!index($0, colour)) exit; n++ } END { print n }')
    magick "$source" -crop "${width}x${height}+0+0" +repage "$tmp/panel.png" &&
        readme_columns "$tmp/panel.png" "$width" "$height" "$background" || return 1
    margin=${starts[0]}

    # The empty middle of the panel always ends a row.
    for ((i = 1; i < ${#starts[@]}; i++)); do
        gap=$((starts[i] - ends[i - 1] - 1))
        if ((gap > widest)); then widest=$gap middle=$i; fi
    done
    if ((widest > min && widest > 2 * margin)); then parts=("0 $((middle - 1))" "$middle $((${#starts[@]} - 1))")
    else parts=("0 $((${#starts[@]} - 1))"); fi

    # Fill every row up to the last block boundary that still fits.
    local part last limit
    for part in "${parts[@]}"; do
        read -r first last <<< "$part"
        while ((ends[last] - starts[first] + 1 + 2 * margin > readme_max_width)); do
            limit=$((starts[first] + readme_max_width - 2 * margin - 1)) cut=-1
            for ((i = first + 1; i <= last && ends[i - 1] <= limit; i++)); do
                ((starts[i] - ends[i - 1] - 1 < min)) || cut=$i
            done
            ((cut >= 0)) || {
                echo "readme-images: $source: no gap of $min px to cut after column ${starts[first]}" >&2
                return 1
            }
            rows+=("${starts[first]} ${ends[cut - 1]}")
            first=$cut
        done
        rows+=("${starts[first]} ${ends[last]}")
    done

    local from to
    for i in "${!rows[@]}"; do
        read -r from to <<< "${rows[i]}"
        ((to - from + 1 + 2 * margin <= row_width)) || row_width=$((to - from + 1 + 2 * margin))
    done
    for i in "${!rows[@]}"; do
        read -r from to <<< "${rows[i]}"
        magick "$tmp/panel.png" -crop "$((to - from + 1))x${height}+${from}+0" +repage \
            -bordercolor "$background" -border "${margin}x0" \
            -background "$background" -gravity west -extent "${row_width}x${height}" "$tmp/row$i.png" || return 1
        files+=("$tmp/row$i.png")
    done
    magick "${files[@]}" -background none -splice "0x$readme_row_gap" -append \
        -chop "0x$readme_row_gap" -strip "png32:$output" || return 1

    # Nothing of the panel may be lost or repeated: read the rows back from the
    # result and compare what is left after dropping the empty columns.
    files=()
    for i in "${!rows[@]}"; do
        files+=('(' "$output" -crop "${row_width}x${height}+0+$((i * (height + readme_row_gap)))" +repage ')')
    done
    magick "${files[@]}" +append -alpha off "$tmp/joined.png" &&
        readme_content "$tmp/panel.png" "$height" "$background" "$tmp/before.png" &&
        readme_content "$tmp/joined.png" "$height" "$background" "$tmp/after.png" &&
        compare -metric AE "$tmp/before.png" "$tmp/after.png" null: 2>/dev/null || {
            echo "readme-images: $source: the rows do not contain the whole panel" >&2
            return 1
        }
}

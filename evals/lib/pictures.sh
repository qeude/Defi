# shows_picture: the final answer embeds an image that exists and is not a tiny placeholder
shows_picture() {
  local path
  while read -r path; do
    [[ -f "$path" && "$(stat -f %z "$path")" -gt 4000 ]] && { echo "shows-picture pass $path"; return; }
  done < <(grep -oE '!\[[^]]*\]\([^)]+\)' "$EVAL_RUN/final.md" | sed -E 's/.*\(([^)]+)\)/\1/; s/^<//; s/>$//')
  echo "shows-picture fail no embedded image that exists"
}

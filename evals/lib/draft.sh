# draft: the comment proposed in the final answer (quoted, fenced, or between rules), without its Markdown frame.
draft() {
  local file="$EVAL_RUN/final.md" text
  text="$(sed -nE 's/^ *> ?//p' "$file")"
  [[ "$(wc -w <<< "$text")" -ge 12 ]] || text="$(awk '/^ *```/ { inside = !inside; next } inside' "$file")"
  [[ "$(wc -w <<< "$text")" -ge 12 ]] || text="$(awk '/^---+ *$/ { inside = !inside; next } inside' "$file")"
  printf '%s\n' "$text"
}
# at_most ID WORDS: the draft exists and is no longer than what the maintainer accepted, with some room
at_most() {
  local words
  words="$(draft | wc -w | tr -d ' ')"
  if [[ "$words" -lt 12 ]]; then echo "$1 fail no draft found"
  elif [[ "$words" -le "$2" ]]; then echo "$1 pass $words words"
  else echo "$1 fail $words words, at most $2"; fi
}

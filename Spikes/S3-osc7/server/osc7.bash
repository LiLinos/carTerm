# ~/.config/carterm/osc7.bash — technical-design.md §7.3, unchanged.
__carterm_osc7() {
  local LC_ALL=C s="$PWD" out="" c i
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "$c" in
      [a-zA-Z0-9/._~-]) out+="$c" ;;
      *) printf -v c '%%%02X' "'$c"; out+="${c: -3}" ;;
    esac
  done
  printf '\033]7;file://%s%s\033\\' "${CARTERM_OSC7_HOST:-localhost}" "$out"
}
PROMPT_COMMAND="__carterm_osc7${PROMPT_COMMAND:+; $PROMPT_COMMAND}"

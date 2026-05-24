#!/bin/bash
# claude-code-statusline - Custom status line for Claude Code CLI
# https://github.com/ueki-interpark/claude-code-statusline

input=$(cat)

# JSON parser using sed/grep (no external dependencies like jq)
get_json_value() {
  echo "$input" | sed 's/,/\n/g; s/[{}]//g; s/\[//g; s/\]//g' | sed 's/^ *//' | \
    grep "\"$1\"" | sed 's/.*"'"$1"'" *: *//; s/^ *"//; s/" *$//; s/ *$//' | \
    sed 's/\\\\/\\/g'
}

# Extract nested rate_limit used_percentage by window name
get_rate_limit() {
  local window=$1
  echo "$input" | grep -oE "\"$window\"[^}]*\"used_percentage\" *: *[0-9.]+" | grep -oE '[0-9.]+$'
}

# Extract effort.level (low/medium/high/xhigh/max). Empty when model doesn't support effort.
get_effort_level() {
  echo "$input" | grep -oE '"effort"[^}]*"level"[[:space:]]*:[[:space:]]*"[a-z]+"' | grep -oE '"[a-z]+"$' | tr -d '"'
}

MODEL=$(get_json_value 'display_name')
MODEL="${MODEL:-unknown}"
CWD=$(get_json_value 'cwd')

# Auto-compact threshold from env var (default 95%)
COMPACT_THRESHOLD="${CLAUDE_AUTOCOMPACT_PCT_OVERRIDE:-95}"

# Token-based precise usage, normalized to auto-compact threshold
INPUT_TOKENS=$(get_json_value 'input_tokens')
OUTPUT_TOKENS=$(get_json_value 'output_tokens')
CACHE_CREATE=$(get_json_value 'cache_creation_input_tokens')
CACHE_READ=$(get_json_value 'cache_read_input_tokens')
CTX_WINDOW=$(get_json_value 'context_window_size')
[[ -z "$INPUT_TOKENS" || "$INPUT_TOKENS" == "null" ]] && INPUT_TOKENS=0
[[ -z "$OUTPUT_TOKENS" || "$OUTPUT_TOKENS" == "null" ]] && OUTPUT_TOKENS=0
[[ -z "$CACHE_CREATE" || "$CACHE_CREATE" == "null" ]] && CACHE_CREATE=0
[[ -z "$CACHE_READ" || "$CACHE_READ" == "null" ]] && CACHE_READ=0
[[ -z "$CTX_WINDOW" || "$CTX_WINDOW" == "null" ]] && CTX_WINDOW=0

USED_TOKENS=$(( INPUT_TOKENS + OUTPUT_TOKENS + CACHE_CREATE + CACHE_READ ))

if [ "$CTX_WINDOW" -gt 0 ] 2>/dev/null && awk "BEGIN {exit !($COMPACT_THRESHOLD > 0)}"; then
  RAW_PCT=$(awk "BEGIN {printf \"%.4f\", ($USED_TOKENS / $CTX_WINDOW) * 100}")
  ADJUSTED_USED=$(awk "BEGIN {printf \"%.1f\", ($RAW_PCT / $COMPACT_THRESHOLD) * 100}")
  ADJUSTED_REMAINING=$(awk "BEGIN {printf \"%.1f\", 100 - ($RAW_PCT / $COMPACT_THRESHOLD) * 100}")
else
  ADJUSTED_USED="0.0"
  ADJUSTED_REMAINING="100.0"
fi

# Format token counts for display (e.g. 15234 -> "15.2K", 1234567 -> "1.2M")
fmt_tokens() {
  local n=$1
  if [ "$n" -ge 1000000 ] 2>/dev/null; then
    awk "BEGIN {printf \"%.1fM\", $n / 1000000}"
  elif [ "$n" -ge 1000 ] 2>/dev/null; then
    awk "BEGIN {printf \"%.1fK\", $n / 1000}"
  else
    printf '%s' "$n"
  fi
}
USED_FMT=$(fmt_tokens "$USED_TOKENS")
ADJUSTED_USED_INT=$(printf "%.0f" "$ADJUSTED_USED")

# Color definitions (use $'...' to embed actual escape characters)
CYAN=$'\033[36m'
GREEN=$'\033[32m'
YELLOW=$'\033[33m'
RED=$'\033[31m'
MAGENTA=$'\033[35m'
DIM=$'\033[2m'
BOLD=$'\033[1m'
RESET=$'\033[0m'

# Context usage color coding (based on adjusted percentage)
if [ "$ADJUSTED_USED_INT" -ge 80 ]; then
  CTX_COLOR="$RED"
elif [ "$ADJUSTED_USED_INT" -ge 50 ]; then
  CTX_COLOR="$YELLOW"
else
  CTX_COLOR="$GREEN"
fi

# Context usage progress bar (based on adjusted percentage)
FILLED=$((ADJUSTED_USED_INT / 5))
EMPTY=$((20 - FILLED))
BAR=$(printf "%${FILLED}s" | tr ' ' '#')$(printf "%${EMPTY}s" | tr ' ' '-')

# TrueColor gradient: green -> yellow -> red (based on percentage)
gradient_color() {
  local pct=$1
  local r g b
  if [ "$pct" -lt 50 ]; then
    r=$(awk "BEGIN {printf \"%.0f\", $pct * 5.1}")
    g=200
    b=80
  else
    r=255
    g=$(awk "BEGIN {v = 200 - ($pct - 50) * 4; printf \"%.0f\", (v > 0 ? v : 0)}")
    b=60
  fi
  printf '\033[38;2;%d;%d;%dm' "$r" "$g" "$b"
}

# Fine bar with block elements (single awk call)
fine_bar() {
  local pct=$1
  local width=${2:-10}
  awk -v pct="$pct" -v w="$width" 'BEGIN {
    if (pct < 0) pct = 0
    if (pct > 100) pct = 100
    filled = pct * w / 100
    full = int(filled)
    frac = int((filled - full) * 8)
    split(" ,▏,▎,▍,▌,▋,▊,▉,█", blk, ",")
    b = ""
    for (i = 0; i < full; i++) b = b "█"
    if (full < w) {
      b = b blk[frac + 1]
      for (i = 0; i < w - full - 1; i++) b = b "▒"
    }
    printf "%s", b
  }'
}

# Rate limit display with fine bar and TrueColor gradient
rate_bar() {
  local label=$1
  local pct=$2
  if [ -z "$pct" ] || [ "$pct" == "null" ]; then
    printf '%s %s▒▒▒▒▒▒▒▒▒▒%s --%% ' "$label" "$DIM" "$RESET"
    return
  fi
  local pct_int=$(printf "%.0f" "$pct")
  local color=$(gradient_color "$pct_int")
  local bar=$(fine_bar "$pct_int")
  printf '%s %s%s %s%%%s' "$label" "$color" "$bar" "$pct_int" "$RESET"
}

# Extract rate limits
RATE_5H=$(get_rate_limit 'five_hour')
RATE_7D=$(get_rate_limit 'seven_day')

# Extract reasoning effort and build colored display segment
EFFORT_LEVEL=$(get_effort_level)
EFFORT_DISPLAY=""
if [ -n "$EFFORT_LEVEL" ]; then
  case "$EFFORT_LEVEL" in
    low)    EFFORT_DISPLAY=" ⚡${DIM}${EFFORT_LEVEL}${RESET}" ;;
    medium) EFFORT_DISPLAY=" ⚡${YELLOW}${EFFORT_LEVEL}${RESET}" ;;
    high)   EFFORT_DISPLAY=" ⚡${GREEN}${EFFORT_LEVEL}${RESET}" ;;
    xhigh)  EFFORT_DISPLAY=" ⚡${CYAN}${EFFORT_LEVEL}${RESET}" ;;
    max)    EFFORT_DISPLAY=" ⚡${BOLD}${MAGENTA}${EFFORT_LEVEL}${RESET}" ;;
    *)      EFFORT_DISPLAY=" ⚡${EFFORT_LEVEL}" ;;
  esac
fi

# Normalize backslashes to forward slashes (for Windows paths)
CWD=$(printf '%s' "$CWD" | tr '\\' '/')

# Normalize Windows drive letter (C:/Users/... -> /c/Users/...)
if [[ "$CWD" =~ ^([A-Za-z]):/ ]]; then
  CWD="/${BASH_REMATCH[1],,}${CWD:2}"
fi

# Shorten path to max 2 levels deep (replace $HOME with ~)
DIR="${CWD/#$HOME/\~}"
# Count slash-separated components
COMP_COUNT=$(printf '%s' "$DIR" | tr -cd '/' | wc -c)
if [ "$COMP_COUNT" -gt 3 ]; then
  LAST_TWO=$(printf '%s' "$DIR" | awk -F'/' '{print $(NF-1)"/"$NF}')
  if [[ "$DIR" == \~/* ]]; then
    SHORT_DIR="~/.../${LAST_TWO}"
  else
    SHORT_DIR="/.../${LAST_TWO}"
  fi
else
  SHORT_DIR="$DIR"
fi

# Get current Git branch
BRANCH=""
if [ -n "$CWD" ] && git -C "$CWD" rev-parse --git-dir >/dev/null 2>&1; then
  BRANCH=$(git -C "$CWD" branch --show-current 2>/dev/null)
fi

# Line 1: Model, effort, location and branch
if [ -n "$BRANCH" ]; then
  LINE1="🤖 ${DIM}${MODEL}${RESET}${EFFORT_DISPLAY} 🔀 ${CYAN}${SHORT_DIR}${RESET} ${DIM}on${RESET} 🌿 ${MAGENTA}${BRANCH}${RESET}"
else
  LINE1="🤖 ${DIM}${MODEL}${RESET}${EFFORT_DISPLAY} 📂 ${CYAN}${SHORT_DIR}${RESET}"
fi

# Line 2: Tokens and context usage
LINE2="📊 ${GREEN}${USED_FMT}${RESET} | 🧠 ${CTX_COLOR}[${BAR}] ${ADJUSTED_USED}%${RESET} | 🔄 ${CTX_COLOR}${ADJUSTED_REMAINING}%${RESET}"

# Line 3: Rate limits (Fine Bar + Gradient style)
LINE3="🚦 $(rate_bar '5h' "$RATE_5H") ${DIM}│${RESET} $(rate_bar '7d' "$RATE_7D")"

printf '%s\n' "$LINE1"
printf '%s\n' "$LINE2"
printf '%s\n' "$LINE3"

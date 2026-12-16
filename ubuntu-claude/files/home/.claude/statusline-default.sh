#!/usr/bin/env bash

# This is the default status line, create `$HOME/.claude/statusline.sh` to override default

input=$(cat)

cwd=$(echo "$input" | jq -r '.cwd')
model=$(echo "$input" | jq -r '.model.display_name // empty')
ctx_used=$(echo "$input" | jq -r '.context_window.used_percentage // empty')
ctx_tokens=$(echo "$input" | jq -r '.context_window.total_input_tokens // empty')
ctx_size=$(echo "$input" | jq -r '.context_window.context_window_size // empty')
rate_five_hour=$(echo "$input" | jq -r '.rate_limits.five_hour.used_percentage // empty')
rate_seven_day=$(echo "$input" | jq -r '.rate_limits.seven_day.used_percentage // empty')

BAR_WIDTH=20

# formats a token count as "X.Yk" or "X.YM", trimming a trailing ".0"
fmt_tokens() {
  LC_ALL=C awk -v n="$1" 'BEGIN {
    if (n >= 1000000) { v = n / 1000000; unit = "M" }
    else { v = n / 1000; unit = "k" }
    s = sprintf("%.1f", v)
    sub(/\.0$/, "", s)
    printf "%s%s", s, unit
  }'
}

# render a compact progress bar: usage_pct label
# e.g. render_bar 38 "Session"  →  Session ████░░░░░░░░░░░░░░░░ 38%
render_bar() {
  local pct="$1"
  local label="$2"
  local pct_int
  pct_int=$(LC_ALL=C printf '%.0f' "$pct")

  # color only at 50%+
  local color reset
  if [ "$pct_int" -ge 50 ]; then
    color='\033[00;33m'   # yellow
    reset='\033[0m'
  else
    color='' reset=''
  fi

  local filled empty
  filled=$(( pct_int * BAR_WIDTH / 100 ))
  [ "$filled" -gt "$BAR_WIDTH" ] && filled=$BAR_WIDTH
  empty=$(( BAR_WIDTH - filled ))

  local bar="" i=0
  while [ "$i" -lt "$filled" ]; do bar="${bar}█"; i=$(( i + 1 )); done
  i=0
  while [ "$i" -lt "$empty" ]; do bar="${bar}░"; i=$(( i + 1 )); done

  printf '%b%s %s %d%%%b' "$color" "$label" "$bar" "$pct_int" "$reset"
}

# color for a usage %: pale green (256-color 157) below 50%, yellow at 50%+, red at 80%+
pct_color() {
  if [ "$1" -ge 80 ]; then
    printf '\033[01;31m'
  elif [ "$1" -ge 50 ]; then
    printf '\033[00;33m'
  else
    printf '\033[38;5;157m'
  fi
}

# render a usage block colored by its %: usage_pct text
# e.g. render_block 34 "2CPU 34%"  →  [2CPU 34%]
render_block() {
  printf '%s[%s]\033[00m' "$(pct_color "$1")" "$2"
}

# ── Line 1: [MSB📦][CPU][RAM] user@host:cwd ────────────────────────

# [MSB📦] (only in sandbox)
if [ -d /.msb ]; then
  printf '\033[01;33m[MSB📦]\033[00m'
fi

# [NCPUXXX%][N.NGoXXX%] (3 chars reserved per % so the line doesn't jump)
# CPU %: average since the previous call (counters from /proc/stat, kept in a state file, so no sleep)
cpu_state="${XDG_RUNTIME_DIR:-/tmp}/claude-statusline-cpu.$(id -u)"
read -r _ cpu_user cpu_nice cpu_system cpu_idle cpu_iowait cpu_irq cpu_softirq cpu_steal _ < /proc/stat
cpu_total=$(( cpu_user + cpu_nice + cpu_system + cpu_idle + cpu_iowait + cpu_irq + cpu_softirq + cpu_steal ))
cpu_idle_all=$(( cpu_idle + cpu_iowait ))
cpu_pct=0
if [ -r "$cpu_state" ]; then
  read -r cpu_prev_total cpu_prev_idle < "$cpu_state"
  cpu_dt=$(( cpu_total - cpu_prev_total ))
  cpu_di=$(( cpu_idle_all - cpu_prev_idle ))
  [ "$cpu_dt" -gt 0 ] && cpu_pct=$(( (100 * (cpu_dt - cpu_di) + cpu_dt / 2) / cpu_dt ))
fi
printf '%s %s\n' "$cpu_total" "$cpu_idle_all" > "$cpu_state" 2>/dev/null
render_block "$cpu_pct" "$(printf '%sCPU%3d%%' "$(nproc)" "$cpu_pct")"

# RAM %: (MemTotal - MemAvailable) / MemTotal, total in Go
read -r ram_pct ram_go < <(LC_ALL=C awk '
  /^MemTotal:/ { total = $2 }
  /^MemAvailable:/ { avail = $2 }
  END { printf "%d %.1f\n", total ? 100 * (total - avail) / total + 0.5 : 0, total / 1048576 }
' /proc/meminfo)
render_block "$ram_pct" "$(printf '%sGo%3d%%' "$ram_go" "$ram_pct")"
printf ' '

# user@host:cwd
printf '\033[01;32m%s@%s\033[00m:\033[01;34m%s\033[00m' "$(whoami)" "$(hostname -s)" "$cwd"

# git branch (+ worktree name if $cwd is a linked worktree, i.e. its .git is a file, not a dir)
git_branch=$(git -C "$cwd" symbolic-ref --short -q HEAD 2>/dev/null)
[ -z "$git_branch" ] && git_branch=$(git -C "$cwd" rev-parse --short HEAD 2>/dev/null)

if [ -n "$git_branch" ]; then
  git_worktree=""
  git_toplevel=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)
  [ -n "$git_toplevel" ] && [ -f "$git_toplevel/.git" ] && git_worktree=$(basename "$git_toplevel")

  printf ' \033[00;36m[%s' "$git_branch"
  [ -n "$git_worktree" ] && printf '|%s' "$git_worktree"
  printf ']\033[0m'
fi

# ── Line 2: model + context ──────────────────────────────────────────────────

printf '\n'

# model (strip any parenthetical suffix, e.g. " (1M context)")
if [ -n "$model" ]; then
  model_clean=$(echo "$model" | sed -E 's/[[:space:]]*\([^)]*\)[[:space:]]*$//')
  printf '\033[00;35m[%s]\033[00m' "$model_clean"
fi

# context: [used/total XXX%] (3 chars reserved per %, like the CPU/RAM blocks)
if [ -n "$ctx_used" ]; then
  ctx_int=$(LC_ALL=C printf '%.0f' "$ctx_used")
  used_fmt=""
  total_fmt=""
  [ -n "$ctx_tokens" ] && used_fmt=$(fmt_tokens "$ctx_tokens")
  [ -n "$ctx_size" ] && total_fmt=$(fmt_tokens "$ctx_size")

  if [ -n "$used_fmt" ] && [ -n "$total_fmt" ]; then
    render_block "$ctx_int" "$(printf '%s/%s%3d%%' "$used_fmt" "$total_fmt" "$ctx_int")"
  else
    render_block "$ctx_int" "$(printf '%d%%' "$ctx_int")"
  fi
fi

# ── Line 3: plan consumption progress bars (only when rate limit data exists) ─

if [ -n "$rate_seven_day" ] || [ -n "$rate_five_hour" ]; then
  printf '\n'
  if [ -n "$rate_seven_day" ]; then
    render_bar "$rate_seven_day" "Week"
  fi
  if [ -n "$rate_seven_day" ] && [ -n "$rate_five_hour" ]; then
    printf ' | '
  fi
  if [ -n "$rate_five_hour" ]; then
    render_bar "$rate_five_hour" "Session"
  fi
fi

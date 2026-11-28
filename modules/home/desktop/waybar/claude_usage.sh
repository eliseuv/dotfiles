#!/usr/bin/env bash

CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/waybar-agent-usage"
CACHE_FILE="$CACHE_DIR/usage.json"
CACHE_TTL=300
CREDS_FILE="$HOME/.claude/.credentials.json"
CODEX_AUTH_FILE="$HOME/.codex/auth.json"
REFRESH_BUFFER=300
CLIENT_ID="9d1c250a-e61b-44d9-88ed-5944d1962f5e" # Claude CLI OAuth client ID
TOKEN_URL="https://platform.claude.com/v1/oauth/token"
USAGE_URL="https://api.anthropic.com/api/oauth/usage"
CODEX_USAGE_URL="https://chatgpt.com/backend-api/wham/usage"

read_cache() {
    jq -ce 'select(type == "object" and (.next_at | type == "number"))' "$CACHE_FILE" 2>/dev/null ||
        printf '%s\n' '{"next_at":0,"claude":{},"codex":{}}'
}

refresh_claude_token() {
    local creds refresh_token expires_at now_ms refresh_body resp
    local new_access_token new_refresh_token expires_in new_expires_at tmp
    creds=$(cat "$CREDS_FILE")
    refresh_token=$(jq -r '.claudeAiOauth.refreshToken // empty' <<< "$creds")
    expires_at=$(jq -r '.claudeAiOauth.expiresAt // 0' <<< "$creds")

    now_ms=$(($(date +%s) * 1000))

    if [ -n "$refresh_token" ] && [ $((expires_at - now_ms)) -lt $((REFRESH_BUFFER * 1000)) ]; then
        refresh_body=$(jq -nc --arg ci "$CLIENT_ID" --arg rt "$refresh_token" \
            '{grant_type: "refresh_token", client_id: $ci, refresh_token: $rt}')

        resp=$(curl -s --max-time 10 -X POST "$TOKEN_URL" \
            -H "Content-Type: application/json" \
            -H "anthropic-beta: oauth-2025-04-20" \
            --data "$refresh_body") || resp=""

        new_access_token=$(jq -r '.access_token // empty' <<< "$resp" 2>/dev/null)

        if [ -n "$new_access_token" ]; then
            new_refresh_token=$(jq -r '.refresh_token // empty' <<< "$resp")
            expires_in=$(jq -r '.expires_in // 0' <<< "$resp")
            new_expires_at=$(( $(date +%s) * 1000 + expires_in * 1000 ))

            tmp=$(mktemp "${CREDS_FILE}.XXXXXX") || return
            jq --arg at "$new_access_token" \
               --arg rt "${new_refresh_token:-$refresh_token}" \
               --argjson ea "$new_expires_at" \
               '.claudeAiOauth.accessToken = $at | .claudeAiOauth.refreshToken = $rt | .claudeAiOauth.expiresAt = $ea' \
               "$CREDS_FILE" > "$tmp" && mv "$tmp" "$CREDS_FILE"
            rm -f "$tmp"
        fi
    fi
}

fetch_provider() {
    local provider=$1 previous=$2 url token account status body normalized
    local -a headers

    case "$provider" in
        claude)
            url=$USAGE_URL
            if [ -f "$CREDS_FILE" ]; then
                refresh_claude_token
            fi
            token=$(jq -r '.claudeAiOauth.accessToken // empty' "$CREDS_FILE" 2>/dev/null)
            headers=(-H "anthropic-beta: oauth-2025-04-20")
            ;;
        codex)
            url=$CODEX_USAGE_URL
            token=$(jq -r '.tokens.access_token // empty' "$CODEX_AUTH_FILE" 2>/dev/null)
            account=$(jq -r '.tokens.account_id // empty' "$CODEX_AUTH_FILE" 2>/dev/null)
            headers=(-H "chatgpt-account-id: $account")
            ;;
    esac
    if [ -z "$token" ]; then
        provider_failure "$previous" "Sign-in required"
        return
    fi

    if ! status=$(curl -sS --max-time 10 -o "$response_body" -D "$response_headers" \
        -w '%{http_code}' "$url" -H "Authorization: Bearer $token" "${headers[@]}"); then
        provider_failure "$previous" "Request failed"
        return
    fi
    if [ "$status" = 429 ]; then
        remember_retry_after
        provider_failure "$previous" "Rate limited"
        return
    fi
    if [ "$status" != 200 ]; then
        provider_failure "$previous" "Request failed (HTTP $status)"
        return
    fi

    body=$(cat "$response_body")
    if normalized=$(jq -ce --arg provider "$provider" --argjson now "$(date +%s)" '
        def limit($percent; $reset):
            {percent: ($percent | if type == "number" then round | [0, .] | max | [100, .] | min else null end),
             reset: $reset};
        (if $provider == "claude" then
            {session: limit(.five_hour.utilization; .five_hour.resets_at),
             weekly: limit(.seven_day.utilization; .seven_day.resets_at)}
        else
            .rate_limit |
            {session: limit(.primary_window.used_percent; .primary_window.reset_at),
             weekly: limit(.secondary_window.used_percent; .secondary_window.reset_at)}
        end)
        | select(.session.percent != null or .weekly.percent != null)
        | . + {updated_at: $now, error: ""}
    ' <<< "$body" 2>/dev/null); then
        printf '%s\n' "$normalized"
    else
        provider_failure "$previous" "Usage data unavailable"
    fi
}

provider_failure() {
    jq -c --arg error "$2" '. + {error: $error}' <<< "$1"
}

remember_retry_after() {
    local retry now retry_at
    retry=$(awk 'tolower($1) == "retry-after:" {
        sub(/^[^:]*:[[:space:]]*/, ""); sub(/[[:space:]]+$/, ""); print
    }' "$response_headers" | tail -n 1)
    now=$(date +%s)
    if [[ $retry =~ ^[0-9]{1,10}$ ]]; then
        retry_at=$((now + 10#$retry))
    else
        retry_at=$(date -d "${retry:-now}" +%s 2>/dev/null) || return
    fi
    printf '%s\n' "$retry_at" >> "$retry_file"
}

refresh_cache() (
    local snapshot now next_at claude codex scratch response_headers response_body retry_file
    umask 077
    mkdir -p "$CACHE_DIR" || return
    exec 200>"$CACHE_DIR/fetch.lock" || return
    flock -w 40 200 || return

    snapshot=$(read_cache)
    now=$(date +%s)
    next_at=$(jq -r '.next_at' <<< "$snapshot")
    [ "$now" -ge "$next_at" ] || return 0

    scratch=$(mktemp -d "$CACHE_DIR/fetch.XXXXXX") || return
    trap 'rm -rf -- "$scratch"' EXIT
    response_headers="$scratch/headers"
    response_body="$scratch/body"
    retry_file="$scratch/retry"

    claude=$(fetch_provider claude "$(jq -c '.claude' <<< "$snapshot")") || return
    codex=$(fetch_provider codex "$(jq -c '.codex' <<< "$snapshot")") || return
    next_at=$(( $(date +%s) + CACHE_TTL ))
    if [ -s "$retry_file" ]; then
        next_at=$(printf '%s\n' "$next_at" | sort -nr - "$retry_file" | head -n 1)
    fi
    jq -nc --argjson claude "$claude" --argjson codex "$codex" --argjson next "$next_at" \
        '{claude: $claude, codex: $codex, next_at: $next}' > "$scratch/usage.json" &&
        mv "$scratch/usage.json" "$CACHE_FILE"
)

render_waybar() {
    jq -c '
        def summary($name; $provider):
            [$provider.session.percent, $provider.weekly.percent] | max as $used |
            ($provider.session.percent // $provider.weekly.percent) as $shown |
            (if $shown == null then "—" else "\($shown)%" end) as $label |
            (if ($provider.error // "") != "" and $shown != null then " · stale" else "" end) as $stale |
            "\($name) \($label)\($stale)" |
            if $used >= 90 then "<span color=\u0027#f38ba8\u0027>\(.)</span>"
            elif $used >= 70 then "<span color=\u0027#e5c07b\u0027>\(.)</span>"
            else . end;
        ([.claude.session.percent, .claude.weekly.percent,
          .codex.session.percent, .codex.weekly.percent] | max) as $max |
        {text: (summary("Claude"; .claude) + "  │  " + summary("Codex"; .codex)),
         tooltip: "Click to open agent usage",
         class: (if $max >= 90 then "critical" elif $max >= 70 then "warning" else "normal" end)}
    ' <<< "$1"
}

case "${1:-waybar}" in
    cache) read_cache ;;
    refresh) refresh_cache ;;
    waybar)
        snapshot=$(read_cache)
        if [ "$(date +%s)" -ge "$(jq -r '.next_at' <<< "$snapshot")" ]; then
            refresh_cache
            snapshot=$(read_cache)
        fi
        render_waybar "$snapshot"
        ;;
    *) exit 2 ;;
esac

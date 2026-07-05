#!/bin/bash
while tmux has-session -t claude 2>/dev/null; do
    sleep 3
    now=$(date +%s)
    tmux list-panes -s -t claude \
        -F '#{pane_id} #{pane_current_command} #{pane_created}' 2>/dev/null | \
    while read -r pane_id cmd created; do
        [ "$pane_id" = "%0" ] && continue
        if [ "$cmd" = "bash" ]; then
            age=$((now - created))
            [ "$age" -gt 10 ] && tmux kill-pane -t "$pane_id" 2>/dev/null
        fi
    done
done

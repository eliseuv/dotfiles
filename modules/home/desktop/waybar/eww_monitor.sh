#!/usr/bin/env bash

popup_placement() {
    local cursor monitors placement
    cursor=$(hyprctl -j cursorpos) || cursor=null
    monitors=$(hyprctl -j monitors) || monitors='[]'
    placement=$(jq -r --argjson cursor "$cursor" '
        def geometry:
            . as $monitor |
            (if (.transform % 2) == 1 then [.height, .width] else [.width, .height] end)
            | map(. / $monitor.scale);
        360 as $popup_width | 12 as $edge_gap |
        (map(select(
            . as $m | geometry as [$width, $height] |
            $cursor != null and
            $cursor.x >= $m.x and $cursor.x < ($m.x + $width) and
            $cursor.y >= $m.y and $cursor.y < ($m.y + $height)
        )) | first) as $clicked |
        [ $clicked.name, (map(select(.focused)) | first | .name), 0 ]
            | map(select(. != null)) as $outputs |
        (if $clicked == null then $edge_gap else
            ($clicked | geometry | first) as $width |
            ($width - ($cursor.x - $clicked.x) - $popup_width / 2) as $desired |
            [[$desired, $width - $popup_width - $edge_gap] | min, $edge_gap] | max | round
        end) as $offset |
        [($outputs | tojson), "\($offset)px"] | @tsv
    ' <<< "$monitors") || placement=$'[0]\t12px'
    printf '%s\n' "$placement"
}

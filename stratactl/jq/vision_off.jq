if has("vision") then
    (((.args // []) | index("--vision")) as $i
     | .vision_disabled = .vision
     | del(.vision)
     | if $i == null then .
       else .vision_disabled_args_index = $i | .args = ((.args // []) | map(select(. != "--vision"))) end)
  else . end

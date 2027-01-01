# NemoChonk: чтение картинок включает ключ nemochonk_vision (путь к файлу), флаг ставит сам сервер
if has("nemochonk_vision") then
    .nemochonk_vision_disabled = .nemochonk_vision | del(.nemochonk_vision)
  elif has("vision") then
    (((.args // []) | index("--vision")) as $i
     | .vision_disabled = .vision
     | del(.vision)
     | if $i == null then .
       else .vision_disabled_args_index = $i | .args = ((.args // []) | map(select(. != "--vision"))) end)
  else . end

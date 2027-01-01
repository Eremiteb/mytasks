# off запоминает индекс --vision в .args (vision_disabled_args_index); on вставляет флаг на тот же
# индекс (больше длины — в конец) и не дублирует, если --vision уже есть
# NemoChonk: чтение картинок включает ключ nemochonk_vision (путь к файлу), флаг ставит сам сервер
if has("nemochonk_vision") then .
elif has("nemochonk_vision_disabled") then
    .nemochonk_vision = .nemochonk_vision_disabled | del(.nemochonk_vision_disabled)
else
  (if has("vision_disabled") then
    ((.args // []) as $a
     | (.vision_disabled_args_index // ($a | length)) as $i
     | .vision = .vision_disabled
     | del(.vision_disabled, .vision_disabled_args_index)
     | if ($a | index("--vision")) == null
       then .args = ($a[0:$i] + ["--vision"] + $a[$i:])
       else . end)
  else . end)
  | if ((.args // []) | any(. == "--vision")) then . else .args += ["--vision"] end
end

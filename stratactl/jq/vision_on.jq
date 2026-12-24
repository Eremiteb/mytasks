# off запоминает индекс --vision в .args (vision_disabled_args_index); on вставляет флаг на тот же
# индекс (больше длины — в конец) и не дублирует, если --vision уже есть
if has("vision_disabled") then
    ((.args // []) as $a
     | (.vision_disabled_args_index // ($a | length)) as $i
     | .vision = .vision_disabled
     | del(.vision_disabled, .vision_disabled_args_index)
     | if ($a | index("--vision")) == null
       then .args = ($a[0:$i] + ["--vision"] + $a[$i:])
       else . end)
  else . end
| if ((.args // []) | any(. == "--vision")) then . else .args += ["--vision"] end

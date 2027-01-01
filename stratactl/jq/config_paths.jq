# Пути из конфига для doctor: исполняемые и данные (exe, tokenizer, vision.*) и значения
# после флагов из .args; вывод — строки «метка<TAB>путь»
(.args // []) as $a
| [ ["exe", .exe], ["tokenizer", .tokenizer] ]
  + (if has("vision") then [["vision.exe", .vision.exe], ["vision.mmproj", .vision.mmproj], ["vision.model", .vision.model]] else [] end)
  + (if has("nemochonk_vision") then [["nemochonk_vision", .nemochonk_vision]] else [] end)
  + [ ["--model", "--pack", "--native", "--native-dense-gguf", "--ple-gguf", "--expert-profile", "--mtp"][] as $f
      | ([ $a | keys[] | select($a[.] == $f) ] | first) as $i
      | select($i != null)
      | [$f, ($a[$i + 1] // "")] ]
| .[] | "\(.[0])\t\(.[1] // "")"

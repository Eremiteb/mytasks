include "lib";
.args as $a
| ([ $a | keys[] | select($a[.] == env.CFG_FLAG) ] | first) as $i
| if $i == null then
    .args = $a + (if env.CFG_HASVAL == "1" then [env.CFG_FLAG, env.CFG_VAL] else [env.CFG_FLAG] end)
  elif env.CFG_HASVAL == "1" then
    if ($i + 1 >= ($a | length)) or ($a[$i + 1] | tok_is_flag) then
      .args = ($a[0:$i + 1] + [env.CFG_VAL] + $a[$i + 1:])
    else
      .args = ($a | .[$i + 1] = env.CFG_VAL)
    end
  else . end

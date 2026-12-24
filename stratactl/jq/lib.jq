def tok_is_flag: type == "string" and startswith("--");
def strip_flag($f):
  if length == 0 then .
  elif .[0] == $f then (.[1:] | (if length > 0 and (.[0] | tok_is_flag | not) then .[1:] else . end) | strip_flag($f))
  else [.[0]] + (.[1:] | strip_flag($f)) end;

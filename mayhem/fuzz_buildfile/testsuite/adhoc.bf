x = foo bar
./: file{a b}: file{c}
{{
  echo $<
  touch $>
}}
if ($x == foo)
  print yes
else
  print $regex.replace($x, 'o+', '0')
print $json.serialize($json.parse('{"a":[1,2]}'))
print $path.leaf(a/b/c.txt) $size($x)

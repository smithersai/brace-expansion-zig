import { expand } from 'brace-expansion';
import { writeFileSync } from 'node:fs';
const rows = [];
const groups = ['{x,y}', '{,,}', '{,x,a,b}', '{1..4}', '{-03..2..2}', '{Z..V}', '{a..e..2}', '{x,{a,b}}', '{{a,b}}', '{a\\,b,c}', '{one}', '{a..}', '{a,b', '\\{a,b\\}', '$'+'{x,y}', '{🍏,🐜}', '{1..1}', '{3..1..0}'];
for (const prefix of ['', 'x', 'src/', '🐜']) {
  for (const a of groups) for (const b of ['', ...groups]) {
    const pattern = prefix + a + b;
    rows.push(JSON.stringify({pattern, expected: expand(pattern)}));
  }
}
for (const pattern of ['src/{{a,b}..c}.zig', '{{1,2}..3}.ts', 'src/{{1,2}\\..3}.{ts,zig}', '{{,a}}', '{a},b\u2028}', '{a},b\u2029}'])
  rows.push(JSON.stringify({pattern, expected: expand(pattern)}));
// These ASCII inputs give byte and UTF-16 budgets the same units.
for (const pattern of ['{{abc,d}}', '{{10,1}..16}', '{{10..16},1}', '{{a,bcd,e}}', '{{1,10}..16}', '{a,bcd,d}']) {
  for (let maxLength = 1; maxLength <= 24; maxLength++) {
    rows.push(JSON.stringify({pattern, max_bytes: maxLength, expected: expand(pattern, {maxLength})}));
  }
}
writeFileSync(new URL('vectors.jsonl', import.meta.url), rows.join('\n')+'\n');

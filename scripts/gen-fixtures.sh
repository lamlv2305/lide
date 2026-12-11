#!/bin/sh
# Writes big.txt (~100 MB, 1.5M code-like lines) and big.go (50k lines of valid Go) into the directory given.
# Never run this with a path inside the repo.
set -e
dir=${1:?usage: gen-fixtures.sh <scratch dir>}
mkdir -p "$dir"
awk 'BEGIN {
  pad = "  // the quick brown fox jumps over the lazy dog, again and again and again"
  for (i = 0; i < 1500000; i++) {
    k = i % 12
    if (k == 0) printf "func handleRequest%d(ctx context.Context, req *Request) (*Response, error) {\n", i
    else if (k == 1) printf "\tif err := validate(req, %d); err != nil { // check input number %d\n", i, i
    else if (k == 2) printf "\t\treturn nil, fmt.Errorf(\"invalid request %d: %%w\", err)\n", i
    else if (k == 3) printf "\t}%s\n", pad
    else if (k == 4) printf "\tconst label%d = \"caf\303\251 \346\227\245\346\234\254\350\252\236 %d\"\n", i, i
    else if (k == 5) printf "\tfor idx := 0; idx < len(req.Items); idx++ {\n"
    else if (k == 6) printf "\t\ttotal += req.Items[idx].Price * %d\n", i % 97
    else if (k == 7) printf "\t}%s\n", pad
    else if (k == 8) printf "\t/* block %d: the quick brown fox jumps over the lazy dog */\n", i
    else if (k == 9) printf "\tresp := &Response{ID: %d, Total: total, Tags: []string{\"a\", \"b\", \"c\"}}\n", i
    else if (k == 10) printf "\treturn resp, nil%s\n", pad
    else printf "}%s\n\n", pad
  }
}' > "$dir/big.txt"
awk 'BEGIN {
  print "package main\n\nimport \"fmt\"\n"
  for (i = 0; i < 4200; i++) {
    printf "func f%d(a int, b string) (int, error) {\n", i
    printf "\tif a > %d {\n\t\treturn a + len(b), nil\n\t}\n", i
    printf "\t// comment %d\n\ts := \"hello %d\"\n", i, i
    printf "\tfor i := 0; i < a; i++ {\n\t\ts += fmt.Sprint(i)\n\t}\n"
    printf "\treturn len(s), nil\n}\n\n"
  }
  print "func main() { fmt.Println(f0(1, \"x\")) }"
}' > "$dir/big.go"
ls -l "$dir/big.txt" "$dir/big.go"
wc -l "$dir/big.txt" "$dir/big.go"

#!/bin/sh
# Runs each tests/*.cea and compares its output; each tests/errors/*.cea must fail with its message.
cd "$(dirname "$0")" || exit 1
CC=${CC:-gcc}
export CC
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
failed=0

for source in tests/*.cea; do
    name=$(basename "$source" .cea)
    if ./cea "$source" -o "$tmp/$name/$name.c" &&
        $CC -std=c99 -pedantic -Wall -Werror $(find "$tmp/$name" -name '*.c') -I tests -o "$tmp/$name/run" -lm &&
        "$tmp/$name/run" | diff "tests/$name.out" -; then
        echo "ok   $name"
    else
        echo "FAIL $name"; failed=1
    fi
done

for source in tests/errors/*.cea; do
    name=$(basename "$source" .cea)
    expected=$(sed -n '1s/^# error: //p' "$source")
    actual=$(timeout 30 ./cea "$source" -o "$tmp/$name.c" 2>&1)
    if [ $? -eq 1 ] && printf '%s' "$actual" | grep -qF "$expected"; then
        echo "ok   error $name"
    else
        echo "FAIL error $name: $actual"; failed=1
    fi
done

exit $failed

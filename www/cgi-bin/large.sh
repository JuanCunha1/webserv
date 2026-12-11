#!/bin/sh

echo "Content-Type: text/plain"
echo ""

i=0
while [ "$i" -lt 100000 ]; do
    echo "This is a CGI output test."
    i=$((i + 1))
done
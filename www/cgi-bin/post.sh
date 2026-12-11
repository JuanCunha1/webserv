#!/bin/sh

BODY=$(cat)

echo "Content-Type: text/plain"
echo ""
echo "CONTENT_LENGTH=$CONTENT_LENGTH"
echo "BODY=$BODY"
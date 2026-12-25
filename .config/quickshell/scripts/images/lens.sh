#!/usr/bin/env bash
# Usage: lens.sh <image.png>
# Lens only shows results to the session that uploaded the image, so the
# browser has to do the upload: open a page that submits the image itself.
set -euo pipefail

image=$1
page="${image%.*}-lens.html"

umask 077
{
    cat <<'HTML'
<!doctype html>
<meta charset="utf-8">
<title>Google Lens</title>
<form method="post" enctype="multipart/form-data" action="https://lens.google.com/v3/upload">
<input type="file" name="encoded_image" hidden>
</form>
<script>
const data = `
HTML
    base64 -w0 "$image"
    cat <<'HTML'
`;
const bytes = Uint8Array.from(atob(data), c => c.charCodeAt(0));
const transfer = new DataTransfer();
transfer.items.add(new File([bytes], "screenshot.png", { type: "image/png" }));
document.querySelector("input").files = transfer.files;
document.querySelector("form").submit();
</script>
HTML
} > "$page"

xdg-open "$page"

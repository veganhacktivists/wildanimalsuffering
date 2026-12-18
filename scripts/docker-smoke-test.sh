#!/usr/bin/env bash
# Builds the production image, starts it and checks that it serves the static export.
set -euo pipefail

cd "$(dirname "$0")/.."

image_tag="${IMAGE_TAG:-wildanimalsuffering:smoke-test}"
container_name="wildanimalsuffering-smoke-test"

cleanup() {
  docker rm --force "$container_name" > /dev/null 2>&1 || true
}
trap cleanup EXIT

fail() {
  echo "FAIL: $1" >&2
  docker logs "$container_name" >&2 || true
  exit 1
}

status_of() {
  curl --silent --output /dev/null --write-out '%{http_code}' "$base_url$1"
}

docker build --tag "$image_tag" .

cleanup
docker run --detach --name "$container_name" --publish 127.0.0.1::80 "$image_tag" > /dev/null
base_url="http://$(docker port "$container_name" 80/tcp | head -n 1)"

health_status="starting"
for _ in $(seq 1 30); do
  health_status="$(docker inspect --format '{{.State.Health.Status}}' "$container_name")"
  if [ "$health_status" != "starting" ]; then
    break
  fi
  sleep 2
done
if [ "$health_status" != "healthy" ]; then
  fail "container health is '$health_status', expected 'healthy'"
fi
echo "Container is healthy at $base_url"

home_page="$(curl --silent --show-error --fail "$base_url/")" || fail "GET / did not return 200"
if ! grep -q "<title[^>]*>Wild Animal Suffering" <<< "$home_page"; then
  fail "home page has no Wild Animal Suffering title"
fi

arabic_page="$(curl --silent --show-error --fail "$base_url/ar/")" || fail "GET /ar/ did not return 200"
if ! grep -q '<html lang="ar"[^>]*dir="rtl"' <<< "$arabic_page"; then
  fail "/ar/ is not the right-to-left Arabic page"
fi

locale_redirect="$(curl --silent --output /dev/null --write-out '%{http_code} %header{location}' "$base_url/de")"
if [ "$locale_redirect" != "301 /de/" ]; then
  fail "GET /de returned '$locale_redirect', expected '301 /de/'"
fi

script_path="$(grep -o '/_next/static/chunks/[^"]*\.js' <<< "$home_page" | head -n 1)"
if [ -z "$script_path" ]; then
  fail "home page does not reference a built JavaScript chunk"
fi
script_type="$(curl --silent --output /dev/null --write-out '%{http_code} %{content_type}' "$base_url$script_path")"
if [ "$script_type" != "200 application/javascript" ]; then
  fail "GET $script_path returned '$script_type'"
fi

for path in /sitemap.xml /robots.txt /umami/script.js; do
  path_status="$(status_of "$path")"
  if [ "$path_status" != "200" ]; then
    fail "GET $path returned $path_status"
  fi
done

missing_page="$(curl --silent --write-out '\n%{http_code}' "$base_url/missing-page")"
if [ "$(tail -n 1 <<< "$missing_page")" != "404" ]; then
  fail "GET /missing-page did not return 404"
fi
if ! grep -q "This page could not be found" <<< "$missing_page"; then
  fail "GET /missing-page did not serve the Next.js 404 page"
fi

server_header="$(curl --silent --head "$base_url/" | grep -i '^server:' | tr -d '\r')"
if ! grep -qi 'nginx/' <<< "$server_header"; then
  fail "unexpected server header '$server_header'"
fi

echo "Smoke test passed ($server_header, chunk $script_path)"

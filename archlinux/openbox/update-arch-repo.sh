#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="${1:-$HOME/arch-repo}"
GH_REPO="${GH_REPO:-definitly486/cloud}"
RELEASE_TAG="${RELEASE_TAG:-arch}"
DB_NAME="${DB_NAME:-arch}"

for cmd in repo-add gh; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Ошибка: не найдена команда '$cmd'." >&2
    exit 1
  fi
done

if [[ ! -d "$REPO_DIR" ]]; then
  echo "Ошибка: каталог '$REPO_DIR' не существует." >&2
  exit 1
fi

cd "$REPO_DIR"

shopt -s nullglob
pkgs=(./*.pkg.tar.zst ./*.pkg.tar.xz)
shopt -u nullglob

if (( ${#pkgs[@]} == 0 )); then
  echo "Ошибка: в '$REPO_DIR' нет файлов *.pkg.tar.zst или *.pkg.tar.xz." >&2
  exit 1
fi

# GitHub Releases заменяет двоеточия (например, epoch 1:1.2.3) и пробелы в именах файлов,
# из-за чего имя ассета перестаёт совпадать с записью внутри .db.
bad_names=0
for pkg in "${pkgs[@]}"; do
  base="$(basename "$pkg")"
  if [[ "$base" =~ [^A-Za-z0-9._+@~-] ]]; then
    echo "Ошибка: недопустимые для GitHub символы в имени файла: $base" >&2
    bad_names=1
  fi
done
if (( bad_names != 0 )); then
  echo "Пересоберите пакет без epoch (:) и лишних символов в имени." >&2
  exit 1
fi

db_archive="${DB_NAME}.db.tar.gz"
files_archive="${DB_NAME}.files.tar.gz"
db_plain="${DB_NAME}.db"
files_plain="${DB_NAME}.files"

# Пересобираем базу с нуля, чтобы удалённые из папки пакеты не оставались в индексе.
rm -f "$db_archive" "$files_archive" "$db_plain" "$files_plain" \
      "${db_archive}.old" "${files_archive}.old"

repo-add "$db_archive" "${pkgs[@]}"

# Заменяем символические ссылки обычными копиями для GitHub Releases.
rm -f "$db_plain" "$files_plain"
cp -f "$db_archive" "$db_plain"
cp -f "$files_archive" "$files_plain"

if ! gh release view "$RELEASE_TAG" --repo "$GH_REPO" >/dev/null 2>&1; then
  gh release create "$RELEASE_TAG" \
    --repo "$GH_REPO" \
    --title "$RELEASE_TAG" \
    --notes "Arch Linux pacman repository"
fi

gh release upload "$RELEASE_TAG" \
  --repo "$GH_REPO" \
  --clobber \
  "${pkgs[@]}" "$db_plain" "$db_archive" "$files_plain" "$files_archive"

echo "Готово: опубликовано пакетов: ${#pkgs[@]} в $GH_REPO (тег $RELEASE_TAG)."

# Проверки и выпуск

GitHub Actions проверяет main и теги vX.Y.Z. Из корня проекта запустите
`bash scripts/check.sh`, `bash scripts/lint.sh` и `bash scripts/test.sh`.
Зависимости перечислены в [CI](../.github/workflows/ci.yml).

На релизном теге выполните `python3 scripts/package.py vX.Y.Z`, подставив номер версии.
Сравните `dist/SHA256SUMS` с `release/SHA256SUMS`. Основной ZIP и PAK используют
Windows-1251 для русской локали, ZIP с суффиксом -utf8 сохраняет UTF-8.
Пакет содержит копию манифеста из корня репозитория.
[Требования AOA](https://github.com/Allods-Open-Addons/registry/blob/main/docs/developer.md)

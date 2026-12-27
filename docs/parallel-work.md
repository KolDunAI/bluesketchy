# Параллельная работа нескольких агентов

У каждой задачи своя ветка `work/<имя>` и своя рабочая копия `worktrees/<имя>`. Общая папка
`D:\Dev\Flutter\BlueSketchy` остаётся на `main`: в ней не пишут код, там только общий OpenCASCADE.

## Начать
Из корня проекта, имя латиницей:

    powershell -ExecutionPolicy Bypass -File tools/new-worktree.ps1 edge-drawing

Дальше работать только внутри `worktrees/edge-drawing`. Скрипт берёт свежий `origin/main` и ставит ссылку
на готовый OpenCASCADE из общей папки (`core/third_party/occt`). Папка общая: в ней ничего не менять.
Пересборка OpenCASCADE затронет всех, о ней договариваться заранее.

## Собрать и проверить
Git Bash, из корня рабочей копии. Ядро и тесты ядра:

    export _CL_="-D_USE_MATH_DEFINES -utf-8 -Zc:preprocessor"
    cmake -S core -B build-core-win -G "Visual Studio 17 2022" -A x64
    cmake --build build-core-win --config Release -- -m:4
    export PATH="$PWD/build-core-win/Release:$PWD/core/third_party/occt/windows-x64/bin:$PATH"
    build-core-win/Release/bs_tests.exe

Тесты приложения с настоящим ядром (в том же окне):

    export BLUESKETCH_LIB="$(cygpath -m "$PWD")/build-core-win/Release/bluesketch.dll"
    cd app && flutter pub get && flutter test --no-pub -j 4

Приложение: `flutter build windows` или `flutter build apk --release` в `app/`. Сборка кладётся в `app/build`
этой копии, поэтому открытое окно BlueSketch из другой копии ей не мешает. Тяжёлые сборки лучше не
запускать сразу в нескольких копиях.

## Отдать работу
Маленькие коммиты в свою ветку, затем:

    git fetch origin
    git rebase origin/main
    # снова собрать и прогнать тесты
    git push origin HEAD:main

Если `main` успел уйти вперёд, git откажет: повторить с `git fetch`. `--force` в `main` не использовать.
Незаконченное сохранять в своей ветке: `git push -u origin HEAD`.
Репозиторий публичный: ключей, паролей и личных данных в коммитах быть не должно. На этом ПК перед отправкой
коммиты проверяет `.git/hooks/pre-push`; если он остановил отправку, убрать ключ из коммитов, а не обходить проверку.
Номер версии в `app/pubspec.yaml` меняет только тот, кто делает общую сборку.

## Закончить

    powershell -ExecutionPolicy Bypass -File tools/remove-worktree.ps1 edge-drawing

Удалять копию только этим скриптом: он сначала снимает ссылку на OpenCASCADE и не трогает незакоммиченное.

## Чего нет в git
Ключи (`start.bat`), ключи подписи, сборки, OpenCASCADE, `backup-pre-*`, архивы, `models/` (кроме одной модели
для теста), `*.psd`, `CLAUDE.md` и настройки ПК. `packages/agent_client_protocol_chat` — отдельный репозиторий.

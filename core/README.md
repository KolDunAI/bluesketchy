# BlueSketch core

C++20 ядро BlueSketch: параметры и формулы, скетчер (PlaneGCS), документ с
таймлайном и undo/redo, файл `.bsk`, C ABI для Flutter. Контракт с интерфейсом —
[`../docs/ffi-api.md`](../docs/ffi-api.md) и [`include/bluesketch.h`](include/bluesketch.h).

## Состояние (этап 2 почти готов)

| Модуль | Где | Готово |
| --- | --- | --- |
| Выражения и единицы | `src/expr` | да |
| Таблица параметров (user / dN / поля операций), циклы, ссылки вперёд | `src/params` | да |
| Скетч: точки, отрезки, окружности, дуги, прямоугольники (3 вида), 14 ограничений, 6 типов размеров | `src/sketch` | да |
| Перетаскивание, привязки, выбор пальцем и рамкой, профили с отверстиями | `src/sketch` | да |
| Документ: таймлайн, маркер отката, undo/redo (200 шагов), сессия скетча, события, сцена (опорная геометрия + каркас скетчей) | `src/doc` | да |
| `.bsk` (ZIP: manifest.json, document.json, thumbnail.png) | `src/io` | да |
| Плоскость со смещением от опорной плоскости | `src/doc` | да |
| 3D-модуль `libbs_occt` (OpenCASCADE), ленивая загрузка | `src/occt` | да (Linux) |
| Пересчёт в фоне с отменой и кэшем по операциям, меши тел в сцене | `src/doc/recompute.cpp` | да |
| Выдавливание, вращение, булевы, скругление и фаска по рёбрам, перенос/удаление тел, скетч на грани | `src/doc/recompute.cpp` | да |
| Экспорт STL (двоичный/текстовый, мм/дюймы, по телам) в фоне с отменой | `src/capi` | да |
| Предпросмотр `bs_preview` (тело-инструмент, грубая сетка, в фоне) | `src/doc/recompute.cpp` | да |
| Опорные оси и точки | `src/doc/recompute.cpp` | да |
| Виды для чертежей: проекция с невидимыми линиями, разрезы (`bs_view_project`) | `src/occt`, `src/capi` | да |
| Устойчивые имена граней и рёбер (история построения через OCCT history) | `src/occt` | да |
| Сборка OCCT под Windows/Android (`tools/build_occt.cmake`) | | скрипт готов, проверен на Linux |

## Сборка

Зависимости: CMake ≥ 3.20, компилятор C++20 (GCC 12+, Clang 16+, MSVC 2022 17.6+).
Eigen 3.4 берётся из системы, а если не найден — скачивается автоматически при configure
(`BS_FETCH_EIGEN=ON` по умолчанию, только заголовки, SHA-256 проверяется). Остальное лежит в
`third_party/` (PlaneGCS, nlohmann/json, miniz, doctest).

### Цели CMake и что отдавать приложению

| Цель | Файл (Windows / Android, Linux) | Обязательна | Что это |
| --- | --- | --- | --- |
| `bluesketch` | `bluesketch.dll` / `libbluesketch.so` | да | C API из `include/bluesketch.h`; это её открывает `DynamicLibrary.open` |
| `planegcs` | `planegcs.dll` / `libplanegcs.so` | да | решатель (LGPL, отдельной библиотекой); `bluesketch` грузит её сама как зависимость |
| `bs_occt` | `bs_occt.dll` / `libbs_occt.so` | нет | 3D-модуль на OpenCASCADE; собирается, только если найден OpenCASCADE. Без него `bs_has_3d()` = false, скетчер работает |
| `bs_tests` | — | нет | тесты, по умолчанию только при самостоятельной сборке ядра |

Опции: `BS_WITH_OCCT` (ON), `BS_BUILD_TESTS` (ON только если ядро собирается само, а не через
`add_subdirectory`), `BS_FETCH_EIGEN` (ON).

При подключении через `add_subdirectory` ядро выставляет в родительский CMake переменную
`BLUESKETCH_RUNTIME_TARGETS` — список целей, которые надо положить рядом с приложением
(`bluesketch;planegcs` и, если собран, `bs_occt`).

### Flutter Windows (рекомендуемый путь: ядро собирается вместе с приложением)

В `app/windows/CMakeLists.txt`, после строки `include(flutter/generated_plugins.cmake)`:

```cmake
# BlueSketch core: собирается в составе flutter build windows и кладётся рядом с exe
add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../../core" "${CMAKE_BINARY_DIR}/bluesketch_core")
foreach(bs_target ${BLUESKETCH_RUNTIME_TARGETS})
  install(FILES "$<TARGET_FILE:${bs_target}>"
          DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
endforeach()
```

После `flutter build windows` (или `flutter run -d windows`) библиотеки окажутся в
`app/build/windows/x64/runner/<Debug|Release>/` рядом с `bluesketch.exe`. В Dart:
`DynamicLibrary.open('bluesketch.dll')`. Шаблон Flutter задаёт глобально `UNICODE`; ядро это
учитывает (пути — UTF-8, внутри переводятся в UTF-16, кириллица в путях работает).

Отдельная сборка без Flutter (Developer PowerShell для VS 2022):

```bat
cmake -S core -B build-win -G "Visual Studio 17 2022" -A x64
cmake --build build-win --config Release --target bluesketch
rem результат: build-win\Release\bluesketch.dll и planegcs.dll
```

### Flutter Android (рекомендуемый путь: externalNativeBuild)

В `app/android/app/build.gradle` (Groovy; для `build.gradle.kts` те же поля):

```groovy
android {
    ndkVersion "27.0.12077973"          // r26+ подойдёт
    defaultConfig {
        minSdkVersion 24
        ndk { abiFilters "arm64-v8a", "armeabi-v7a", "x86_64" }
        externalNativeBuild {
            cmake {
                arguments "-DANDROID_STL=c++_shared", "-DBS_BUILD_TESTS=OFF"
                targets "bluesketch", "planegcs"   // + "bs_occt", когда будет OCCT под Android
            }
        }
    }
    externalNativeBuild {
        cmake {
            path "../../../core/CMakeLists.txt"   // от app/android/app до BlueSketchy/core
            version "3.22.1"
        }
    }
}
```

Gradle сам соберёт ядро под каждый ABI (`arm64-v8a` — телефоны, `armeabi-v7a` — 32-битные ARM,
`x86_64` — эмулятор; `x86` можно добавить для старых эмуляторов) и положит в APK
`libbluesketch.so`, `libplanegcs.so` и `libc++_shared.so`. В Dart:
`DynamicLibrary.open('libbluesketch.so')`. Если ARM-эмулятор не нужен, `x86_64` можно убрать,
чтобы сборка шла быстрее.

Ручная сборка без Gradle (например, чтобы положить готовые `.so` в
`app/android/app/src/main/jniLibs/<ABI>/`):

```sh
for ABI in arm64-v8a armeabi-v7a x86_64; do
  cmake -S core -B build-android-$ABI \
    -DCMAKE_TOOLCHAIN_FILE=$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake \
    -DANDROID_ABI=$ABI -DANDROID_PLATFORM=android-24 -DANDROID_STL=c++_shared \
    -DCMAKE_BUILD_TYPE=Release -DBS_BUILD_TESTS=OFF
  cmake --build build-android-$ABI -j --target bluesketch
  mkdir -p app/android/app/src/main/jniLibs/$ABI
  cp build-android-$ABI/libbluesketch.so build-android-$ABI/libplanegcs.so \
     $ANDROID_NDK_HOME/toolchains/llvm/prebuilt/*/sysroot/usr/lib/$(case $ABI in
       arm64-v8a) echo aarch64-linux-android;; armeabi-v7a) echo arm-linux-androideabi;;
       x86_64) echo x86_64-linux-android;; esac)/libc++_shared.so \
     app/android/app/src/main/jniLibs/$ABI/
done
```

Выбирайте один путь: если подключён `externalNativeBuild`, папку `jniLibs` с этими файлами не
заполняйте, иначе Gradle упадёт на дублях.

### Linux (разработка ядра, тесты)

```sh
sudo apt install cmake g++ libocct-*-dev libtbb-dev   # OCCT — по желанию, для 3D
cmake -S core -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j
./build/bs_tests
```

### OpenCASCADE (3D) на Windows и Android

3D-модуль `bs_occt` собирается, только если найден OpenCASCADE. Ядро сначала ищет его в
`core/third_party/occt/<платформа>/` (туда его кладёт скрипт ниже), потом в системе. OCCT
собирается **один раз на машину и платформу** (20–60 минут), дальше сборка приложения о нём не
думает. Берутся только модули моделирования (без визуализации, обмена данными, Tcl, FreeType),
библиотеки разделяемые (LGPL-2.1 с исключением OCCT). Папки `third_party/occt*` в git не идут.

Windows (Developer PowerShell для VS 2022, из папки `BlueSketchy`):

```bat
cmake -DPLATFORM=windows-x64 -P core\tools\build_occt.cmake
```

Android (нужны NDK r26+ и Ninja — оба ставятся из SDK Manager: NDK и CMake 3.22.1, в котором
лежит `ninja`; если `ninja` не в PATH, добавьте `%ANDROID_HOME%\cmake\3.22.1\bin`):

```bat
for %A in (arm64-v8a armeabi-v7a x86_64) do cmake -DPLATFORM=android-%A -DANDROID_NDK=%ANDROID_HOME%\ndk\27.0.12077973 -P core\tools\build_occt.cmake
```

После этого:

- **Windows**: ничего менять не нужно. Следующий `flutter build windows` найдёт OCCT, соберёт
  `bs_occt.dll`, а цикл `install` по `BLUESKETCH_RUNTIME_TARGETS` положит рядом с exe и её, и
  `TK*.dll` (14 штук).
- **Android**: в `targets` у `externalNativeBuild` добавить `"bs_occt"`, а в блок `android {}`
  файла `app/android/app/build.gradle.kts` — папку с библиотеками OCCT (Gradle сам разложит их по
  ABI в APK):

  ```kotlin
  sourceSets["main"].jniLibs.srcDirs("../../../core/third_party/occt/jniLibs")
  ```

- `bs_has_3d()` начнёт возвращать 1. Если библиотеки OCCT не попали рядом, `bs_has_3d()` вернёт 0,
  а текст причины (какая библиотека не нашлась) ядро отдаёт в статусе 3D-операций.

Проверено: Linux x86-64 (GCC 13), в том числе подключение через `add_subdirectory` и
скачивание Eigen. Сборки под Windows и Android на реальной машине ещё не проверялись — в моей
среде нет MSVC и Android NDK. Первая сборка у вас — хороший момент прислать мне лог, если что-то
не так.

## Тесты

60 наборов, около 2900 проверок: выражения, параметры, скетч (решатель, конфликты, перетаскивание,
профили, привязки), интеграционные через C API (сессия скетча, undo/redo, .bsk туда-обратно,
сцена в фоновом потоке), 3D (выдавливание, вырез на грани, скругление, вращение, булевы,
откат, подавление, STL). 3D-тесты пропускаются, если модуль не собран. Чисто под AddressSanitizer/UBSan и ThreadSanitizer.

Бенчмарк перетаскивания: скетч из 300 элементов и 175 ограничений — 0,4 мс на кадр (x86-64,
Release). На слабом ARM ожидаем в 5–10 раз медленнее, то есть 2–4 мс при бюджете 8 мс; замер
на устройстве — задача этапа 1 плана.

## Лицензии

PlaneGCS (LGPL-2.1+) собирается отдельной `libplanegcs`, исходники не изменены — см.
`third_party/planegcs/README.md` и `third_party/README.md`.

# Синхронизация проектов

Код: `app/lib/cloud/`. Проекты (`.bsk`) лежат в папке «BlueSketch» на Google Drive или в облаке с WebDAV.
Сверка идёт при запуске, при возвращении в окно, раз в минуту и после закрытия проекта.

| Файл | Что в нём |
| --- | --- |
| `cloud_sync.dart` | Сверка: кто менялся, что скачать, загрузить, разделить |
| `bsk_signature.dart` | Подпись содержания проекта без времени, превью и кэша |
| `google_drive.dart`, `google_auth.dart` | Drive API v3 и вход |
| `webdav.dart` | Яндекс Диск, Koofr и другие |
| `android/.../GoogleSignIn.kt` | Вход на Android через сервисы Google Play |

## Правила

- Правки не затираются. Если проект меняли на двух устройствах, под своим именем остаётся версия из облака,
  а здешняя становится отдельным проектом с пометкой «правки …».
- Проект, который только открыли и закрыли, изменённым не считается.
- Файл открытого проекта не заменяется (`hold` / `release`). О новой версии говорит плашка с кнопкой «Обновить».
- Удаление переходит на другие устройства, но правка важнее удаления. Удалённый файл 30 дней лежит в корзине
  Диска, а на других устройствах в `Projects/.trash`.
- Если папку в облаке удалили целиком, проекты загружаются в неё снова.

## Настройка Google (один раз)

Приложение просит только доступ `drive.file`: оно видит лишь файлы, которые создало само.

1. [Google Cloud Console](https://console.cloud.google.com/): создать проект и включить в нём Google Drive API.
2. Google Auth Platform: Audience — External, затем «Publish app». В режиме Testing вход слетает каждые 7 дней.
   Branding, раздел App domain (страницы лежат в `docs/`, их публикует GitHub Pages; при изменении работы с данными
   обновить `privacy.html` и `ru/privacy.html`):
   - home page: `https://koldunai.github.io/bluesketchy/`
   - privacy policy: `https://koldunai.github.io/bluesketchy/privacy.html`
   - terms of service: `https://koldunai.github.io/bluesketchy/terms.html`
   - Authorized domains: `koldunai.github.io`
3. Clients, тип Android: пакет `com.bluesketch.bluesketch` и SHA-1 ключа, которым подписан APK
   (`keytool -list -v -keystore ~/.android/debug.keystore -alias androiddebugkey -storepass android`).
   APK, собранный на другом ПК, подписан другим ключом: для него нужен ещё один Android-клиент.
4. Clients, тип Desktop app: скачать JSON и выбрать его в приложении на ПК (Настройки → Облако → Google Drive).
   Вместо этого клиента можно вшить в сборку: `--dart-define=GOOGLE_CLIENT_ID=… --dart-define=GOOGLE_CLIENT_SECRET=…`.

Оба клиента должны быть в одном проекте Google Cloud, иначе устройства не увидят файлы друг друга.
Репозиторий публичный: файл клиента в него не класть.

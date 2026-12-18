# Очки CY03 - своё iOS-приложение

Независимое приложение для iPhone вместо штатного Eyevue Glassapp / Star Glasses.
Умеет: фото, видео, предпросмотр камеры по RTSP и галерею (скачивание файлов с очков по их Wi-Fi).

Собрано по протоколу из репозитория sctg-development/ai-smart-glasses-e09 (REVERSE_ENGINEERING_EYEVUE_BLE_PROTOCOL.md).

## Что внутри

- BLE (CoreBluetooth): GATT-служба AA12, запись команд AA13, ответы AA14, миниатюры/фото AA15.
  Кадр команды: AB 55 len_hi len_lo cmd payload crc; ответ: AC 55 len_hi len_lo cmd payload crc.
- Команды: 0x22 0x31 фото, 0x23 0x00 старт видео, 0x24 0x00 стоп, 0x17 батарея, 0x95 поддержка функций,
  0x67 0x30 включить live (в ответ 0x25 - SSID точки), 0x39 0x30 открыть Wi-Fi для галереи,
  0x44 0x30 0x01 завершить сессию Wi-Fi/live.
- Предпросмотр: rtsp://192.168.169.1/h264 (порт 554), TCP interleaved, H.264, до 800x600.
  Свой RTSP/RTP-клиент (DESCRIBE/SETUP/PLAY, FU-A/STAP-A), кадры идут в AVSampleBufferDisplayLayer.
- Галерея: HTTP на 192.168.169.1:80 (запасной 192.168.49.207): GET /app/getfilelist, GET /<name>.
  Ответ - JSON (info[].files[]: name, size в КиБ, createtimestr, type). Сохранение в Фото через Photos.
- Wi-Fi очков: SSID приходит от очков, пароль 12345678.

## Сборка

Сборка без подписи идёт в GitHub Actions (.github/workflows/build.yml): xcodegen -> xcodebuild -> .ipa.
Локально на Windows ничего собирать не нужно. Результат - артефакт и релиз CY03Cam.ipa.

## Установка на iPhone

1. Подключить iPhone по USB, открыть Sideloadly, перетащить CY03Cam.ipa.
2. Ввести Apple ID, нажать Start. На телефоне: Настройки -> Основные -> VPN и управление устройством -> доверять профилю.
3. При первом запуске разрешить Bluetooth, Фото и Локальную сеть.

## Важно про keepalive на ПК

Фоновый keepalive.py на компьютере держит BLE-связь с очками. Когда очками пользуется телефон,
keepalive лучше выключить (иначе возможна борьба за соединение): скрипты keepalive-off.cmd и keepalive-on.cmd в C:\Users\IlyaD\glasses.

## Ограничения

- Пока телефон в Wi-Fi сети очков, интернета на нём нет.
- AAC-диктофон не скачивается (только фото и видео).
- Приложение не для App Store: подпись бесплатным Apple ID действует 7 дней, потом переустановка через Sideloadly.

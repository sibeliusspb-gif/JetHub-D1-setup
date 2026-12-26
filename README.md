# Установщик JetHome JetHub D1+

Интерактивная установка сервисов JetHub D1+ на Armbian/Debian/Ubuntu ARM64. Скрипт обновляет системные пакеты, подготавливает GPIO при загрузке, устанавливает Docker, Node-RED, Mosquitto и knxd через меню.

## Установка на новом контроллере

Подключитесь к контроллеру по SSH под `root` и выполните команду. Для загрузки проекта нужен доступ к GitHub.

```bash
apt-get update && apt-get install -y git && git clone https://github.com/sibeliusspb-gif/JetHub-D1-setup.git && cd JetHub-D1-setup && bash install.sh
```

Выберите пункт `2` для Docker и Node-RED или пункт `10` для Mosquitto, Docker, Node-RED и всех дополнительных нод. Пункт `3` настраивает knxd отдельно. При первом запуске Node-RED установщик попросит создать логин и пароль редактора. После установки откройте `http://IP-контроллера:1880`.

Настройки Node-RED хранятся в `/docker/node-red/data`. Повторный запуск сохраняет существующие flow и пароль. Образ Node-RED обновляется через тег `latest-debian`.

## Node-RED и Docker

Compose-файлы находятся в `/docker`; данные Node-RED сохраняются в `/docker/node-red/data`. После первой установки скрипт запросит логин и пароль администратора Node-RED. Flow редактор доступен по `http://IP-контроллера:1880`.

Свежая установка получает `nodered/node-red:latest-debian` (Node.js 24). На момент последней проверки тег разрешался в Node-RED 5.0.12 на ARM64. Повторный запуск переводит прежние стандартные теги проекта на `latest-debian`; произвольные пользовательские версии образа не переписывает. Тег `latest-debian` обновляется при последующих pull/recreate контейнера.

Node-RED получает оба порта RS-485 (`/dev/ttyUSB0`, `/dev/ttyUSB1`), GPIO sysfs и каталог 1-Wire. Начальный flow `JetHub D1+ GPIO` содержит узлы трёх реле, четырёх дискретных входов, кнопки FN, двух цветов STAT LED и DS18B20. Кнопки inject для реле и LED срабатывают только при ручном нажатии.

Пункты меню ставят `node-red-contrib-modbus@5.62.1`, `node-red-contrib-knx-ultimate`, `node-red-contrib-influxdb` и `node-red-contrib-telegrambot@19.0.5` по отдельности или вместе. Установка Modbus не выполняет запросы к подключённому устройству и не добавляет аппаратно-зависимые flows. Debian/glibc выбран после Serial RTU SIGSEGV на ARM64 Alpine; похожий обход описан в [Issue #468](https://github.com/BiancoRoyal/node-red-contrib-modbus/issues/468). [Issue #577](https://github.com/BiancoRoyal/node-red-contrib-modbus/issues/577) относится к Node.js 24 и старому вложенному `serialport@10.5.0`. На этом D1+ ранее проверялась работа Serial RTU на Node.js 24.24.0 и Modbus 5.62.1.

Telegram-нода 19.0.5 требует Node.js 22.19 или новее; используемый образ Node-RED на Node.js 24. У версии 19 есть изменения библиотеки Telegram API; для имеющихся flows после обновления следует просмотреть логи на предупреждения `DEPRECATED` и проверить узлы отправки.

На настроенном D1+ проверены все пункты меню. Node-RED запустился с состоянием `healthy`, Compose прошёл `config`, установщик прошёл `bash -n` и `--self-test`, GPIO/KNX/InfluxDB/Telegram ноды загрузились. Для полного теста KNXnet/IP нужен доступный шлюз. Тестовые узлы Serial RTU удалены из штатного flow и установщика.

## KNX

Встроенного KNX TP1 интерфейса у проверенного D1+ нет. Пункт knxd предлагает TPUART serial, KNXnet/IP multicast routing и KNXnet/IP tunneling к IP-шлюзу. USB-вариант убран. Пул клиентов проверяется по конечному адресу: например, `1.1.251:5` допустим (251–255), а `1.1.251:16` отклоняется. Пул не должен включать физический адрес knxd. Для Ethernet tunneling нужен IP KNXnet/IP шлюза.

## GPIO и диагностика

GPIO-карта совпадает с документацией D1+ для Linux 6.2 и новее. Используются стандартные JetHome GPIO sysfs-линии: реле 542/541/540, входы 558/557/556/555, FN 522, красный/зелёный STAT LED 538/539. Входы отправляют сообщение при изменении и повторяют текущее состояние раз в 10 секунд для MQTT диагностики. I²C/SPI не перенастраиваются. Установщик находит фактические sysfs backing directories GPIO и 1-Wire, чтобы контейнер мог читать входы/датчики и управлять выходами без privileged режима. CRC 1-Wire проверяется перед публикацией.

Mosquitto привязывается к приватному bridge Docker на TCP 1883 и недоступен с LAN; к нему подключается Node-RED. Это оставляет MQTT локальным для сервисов контроллера.

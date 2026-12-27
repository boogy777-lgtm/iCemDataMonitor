# Установка iCem Data Monitor для Windows x64

Для Rust используется Inno Setup. Сборка для стенда содержит Host, Shell,
эмулятор, отдельный процесс OPC DA и оригинальный AddIn для .NET Framework 4.8.
Понадобятся установленный iCem и права администратора. После сборки установщик
`*-windows-x64-Setup.exe` и файл `.exe.sha256` находятся в `dist/rust/` от корня
репозитория.
[Порядок сборки и проверки пакета](../rust/installer/README.md).

1. Закройте iCem и приложения монитора. Сохраните копию данных станции. Если
   установлен прежний MSI Data Monitor, удалите его через «Установленные приложения».
   Установщик блокирует обе версии MSI и не заменяет чужую DLL.
2. Запустите `*-windows-x64-Setup.exe`. Выберите каталог iCem, в котором лежит
   папка `Bin`. Модуль попадёт в `Bin\Modules\Burservis.iCem.DataMonitor.dll`.
3. Для внешних клиентов введите IPv4 сетевой карты **этой станции**. Пустое поле
   оставляет Modbus TCP на 127.0.0.1. Установщик не меняет правила брандмауэра.
4. При необходимости включите ярлык Shell и запуск Host при входе пользователя.
   Запустите iCem и Shell. Shell запускает отсутствующий Host. Эмулятор запускается
   отдельно. Параметры COM и Npcap зависят от стенда.

По умолчанию программы находятся в `%ProgramFiles%\Burservis\iCem Data Monitor`.
Путь данных сохранён в `%ProgramData%\Halliburton\iCem\DataMonitoring`.
Host создаёт отсутствующий `config.ini` при первом запуске. Файлом `Data.dat`
управляет AddIn. Адрес Modbus хранится отдельно в `station-network.ini` рядом с Host.

Для тихой установки замените пример IP адресом станции.

```powershell
.\iCemDataMonitor-rust-dev-0.1.0-windows-x64-Setup.exe /VERYSILENT /NORESTART /ICEMDIR="C:\Program Files\Halliburton\iCem" /MODBUSIP=192.0.2.15
```

Для проверки подключитесь с клиентской машины к заданному адресу и порту
`modbus_port` из INI (обычно 502). FC03 и FC04 читают общее зеркало. FC06 и FC16
меняют его до следующего свежего скана активной зоны. Запись в MMF отсутствует.
[Настройки остальных протоколов](../rust/docs/STATION_RECOVERY.ru.md).

Повторный запуск восстанавливает файлы программы и позволяет сменить адрес.
Параметр `/MODBUSIP=127.0.0.1` возвращает локальный доступ. Обновление сохраняет
пути, выбранные опции и адрес. Переход на младшую версию блокируется.
Для переноса в другую папку сначала удалите приложение. Данные станции при
удалении сохраняются. Ранее выпущенные MSI не распознают Inno Setup.
Не устанавливайте их поверх этой версии.

## Legacy MSI: исправленный цикл установки

`dotnet/installer/build-msi.ps1` сохраняет прежний UpgradeCode, ProgramData layout,
скрытую ARP-запись и разрешённый downgrade. Замена версии теперь выполняется
внутри MSI transaction: ошибка нового пакета откатывает удаление старого.
Повторный запуск того же MSI ремонтирует owned files; новый build той же версии
заменяет предыдущую регистрацию. Удаление через `msiexec /x <ProductCode>`
сохраняет пользовательские config/data/logs. Рекурсивного wipe больше нет.

Restart Manager закрывает только владельцев затронутых файлов, сначала штатно.
Принудительное закрытие зависших владельцев требует checkbox либо
`MSIRMSHUTDOWN=1` для текущей операции. При занятых файлах полный UI также
показывает стандартное подтверждение Files in Use: выбрать закрытие приложений
и нажать OK. Checkbox force не заменяет это подтверждение. Отмена до execute sequence
не останавливает процессы/службы; rollback после закрытия Restart Manager
не восстанавливает их состояние.
Опции ярлыка и HKCU autostart по умолчанию выключены; последующие repair/upgrade
сохраняют выбранные paths/options. CLI overrides имеют приоритет; явный `0`
выключает опцию. Выбор относится к пользователю, выполняющему установку.
Новые сохранённые настройки доступны начиная с этого исправления; старый MSI
не записывал custom ICEMDIR/options, поэтому при первом переходе их следует
передать явно. Для уже установленного старого пакета его cached uninstall
остаётся прежним: новый MSI не может переписать код старого cached пакета.

Incoming legacy MSI блокируется при установленном Rust MSI; maintenance уже
установленного legacy продукта остаётся доступным. Автоматического cutover нет.
Production legacy build требует реальный vendor SDK/AddIn. Исключение
`-AllowMissingAddinForCi` разрешено только в GitHub Actions для непубликуемого
smoke-пакета; synthetic lifecycle fixtures не доказывают SDK/runtime parity.

`installer/tests/Test-LegacyInstaller.ps1` выполняет на disposable elevated
Windows VM установку, repeat/repair, same-version rebuild, upgrade/rollback,
разрешённый downgrade, сохранение paths/options/data, owner isolation,
UI Back/Cancel/Remove и проверку разделения семейств MSI. Локально вне CI
требуется явный `-AllowMachineChanges`. Тестовые MSI не входят в release.

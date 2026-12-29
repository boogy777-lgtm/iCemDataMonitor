# iCem Data Monitor

**[Установка бета-версии на Windows x64](docs/install.md)**. Для пакета
`*-external-Setup.exe` нужны установленный iCem и папка `addin` рядом с EXE.
В неё поместите исходные `Burservis.iCem.DataMonitor.dll` и `addin-manifest.json`
из комплекта `turnkey-sdk-addin-7d7c840`. Установщик сверит обе контрольные суммы.
Если этого комплекта нет, на машине с iCem SDK можно
[собрать единый EXE](docs/release.md) без повторной компиляции Rust.

Монитор станции iCem (Halliburton/Burservis): Rust Host и нативная GPUI Shell,
независимый Rust emulator, сохранённый net48 AddIn внутри vendor iCem.exe.
Текущая версия предназначена для стенда. [Трекер N+1](rust/docs/NPLUS1_TRACKER.ru.md)
фиксирует результаты программных проверок. Переход на Rust требует приёмки с
реальным SDK, оборудованием и оператором. Имена EXE пока содержат `-dev`.

## Как проходят данные

![Архитектура: физическая станция или независимый эмулятор передают COM/LAN в iCem; AddIn единолично пишет MMF, Rust Host публикует общий снимок потребителям](docs/images/software-architecture.svg)

[Подробная архитектура и владение](docs/architecture.md).
Физические COM/LAN либо самостоятельный emulator (COM FLECS через внешнюю пару
com0com; LAN ACE через Npcap) подают данные в **iCem.exe**. AddIn переводит их в
MMF layout 5 / `Data.dat` и остаётся **единственным writer**. Host читает MMF
одним acquisition каждые 200 мс, затем разделяет типизированный `Arc<Snapshot>`
между Modbus, Web, MQTT, OPC UA и OPC DA sidecar. Частоты потребителей независимы.
Пассивный LAN sniffer Host обслуживает диагностику, decode/catalog и counters;
он не пишет MMF. Host не запускает и не завершает emulator.

Снятые dormant REST/admin wrappers и serial Tee/Com0ComMonitor не нужны
самостоятельному emulator. **Драйвер com0com сохранён**: он обеспечивает внешнюю
пару портов. [C11: точный объём retirement](docs/LEGACY_REFACTORING_C11.ru.md).
Legacy .NET assemblies остаются reference/build compatibility surface;
фактическая история базового дерева сохраняется в manifest/ledger.

## Что реализовано

- MMF v5: owned copy под native mutex, decode после unlock, один источник снимков.
- Modbus TCP FC03/04/06/16, отдельное writable зеркало и сохранённая политика зон.
- Сохранённая SPA, четыре активных REST GET, история, gRPC/gRPC-Web и local pipe.
- GPUI Shell и emulator UI; отдельные tray/lifecycle, managed logs, CLI.
- Независимый emulator: DFB, COM FLECS, LAN ACE/Npcap, каталоги, units/overrides,
  selftest, LAN diagnostic и stdin/control pipe.
- OPC UA с анонимным доступом для новой станции. MQTT и OPC DA включаются оператором.
- Inno Setup для Windows x64, приложения Rust, обязательный оригинальный net48 AddIn,
  Burservis branding, repair/upgrade/uninstall и сохранение пользовательских данных.

На изолированном стенде [проверьте загрузку AddIn, показания Shell, подписку
OPC UA со второго ПК и откат](rust/docs/BETA_STATION.ru.md). Для перехода на Rust
предусмотрены отдельные [проверки совместимости](rust/docs/PARITY_MATRIX.ru.md)
и [испытания с оборудованием](rust/docs/HARDWARE_ACCEPTANCE.ru.md).

## Сборка и запуск Rust

Windows x64, PowerShell 7.6, Git, rustup, MSVC C++ Build Tools и Windows SDK.
Toolchain закреплён в `rust/rust-toolchain.toml`: Rust **1.99.1**, Edition 2024.
Из `rust/`:

```powershell
cargo fetch --locked
cargo fmt --all --check
cargo check --release --workspace --all-targets --locked --offline
cargo test --release --workspace --locked --offline
cargo clippy --release --workspace --all-targets --locked --offline -- -D warnings
cargo build --release --locked --offline -p icem-host-app -p icem-shell-app -p icem-emulator-app -p icem-opc-da-sidecar
```

Исполняемые файлы: `icem-host-dev.exe`, `icem-shell-dev.exe`, `icem-emulator-engine-dev.exe`.
Shell обеспечивает запуск отсутствующего Host; emulator запускается отдельно.
`icem-emulator-dev.exe` — отдельный FLECS preview с обязательным `--template`,
без COM/LAN/UI; штатное приложение — `icem-emulator-engine-dev.exe`.
Для запуска Host можно указать `--ini PATH`, `--autostart` и порт Web через `--port N`.

Пример запуска после установки в стандартную папку

```powershell
Set-Location "$env:ProgramFiles\Burservis\iCem Data Monitor"
.\icem-shell-dev.exe
.\icem-emulator-engine-dev.exe
.\icem-host-dev.exe snapshot
.\icem-host-dev.exe get main
.\icem-host-dev.exe header
```

Одной `cargo build` недостаточно для default UI launch: рядом с EXE требуются
`assets/` и role catalogs (`emulator/templates/` для emulator), которые раскладывает
release builder. Опциональный `Start-Emulator.ps1` запускает тот же engine с
явными `--desktop --config --templates`.

Изолированный пример без станции (fixture, не живые измерения):

```powershell
cargo run --release -p icem-host-app --bin icem-host-dev -- --modbus-fixture tests/fixtures/bus-v5-minimal.bin --bind 127.0.0.1:1502 --duration-ms 10000
```

Для сборки внешнего установщика из исходников нужны полная история Git,
.NET SDK 10 и Inno Setup 6.7.4. Из корня чистой рабочей копии на машине
с [профилем ICU 26100](rust/docs/ORDINAL_PROVIDERS_2026-11-11.ru.md) выполните

```powershell
pwsh -NoProfile -File .\rust\tools\Build-WindowsRelease.ps1 -Version 0.2.0 -OrdinalProvider icu-26100 -ExternalAddin
```

Сценарий создаст `dist/rust/iCemDataMonitor-rust-dev-0.2.0-windows-x64-Setup.exe`
и файл `.exe.sha256`. GitHub Actions добавляет в имя дистрибутива номер беты
и тип комплекта. Для [сборки с включённым AddIn](rust/installer/README.md)
нужен iCem SDK либо проверенный комплект DLL и манифеста. Прежний MSI
собирается отдельно в `dist/legacy/`.

## Конфигурация и стенд

Данные станции хранятся в `C:\ProgramData\Halliburton\iCem\DataMonitoring`.
Host читает `config.ini` один раз при старте; существующий повреждённый файл
сохраняется и блокирует запуск. Установщик не создаёт `config.ini` или `Data.dat`.
Последний принадлежит AddIn. Emulator владеет собственным `emule_config.xml`;
COM/LAN по умолчанию выключены. Npcap нужен для LAN capture/emission, com0com —
для виртуального COM-стенда. Реальные COM-порты используют физическое соединение.

При первом запуске новой станции работает только OPC UA. Подключайтесь к
`opc.tcp://ИМЯ-СТАНЦИИ:4840/` с настройками Anonymous и None. Любой клиент
с доступом к порту может читать значения, подписываться на изменения и временно
записывать значения тегов. Новое чтение MMF восстанавливает исходные значения.
Панель Shell работает через локальный канал Windows и запоминает выбор оператора.

При включении Modbus TCP слушает все IPv4-интерфейсы на порту
`modbus_port` (по умолчанию 502). Host не отбирает клиентов по IP.
Записи в зеркало активной зоны заменяются при следующем свежем скане MMF.
[Настройки сети и протоколов](rust/docs/STATION_RECOVERY.ru.md).
Web по умолчанию выключен. При включении слушает 127.0.0.1:8090. Acquisition 200 мс не заменяет
`modbus_tick_ms` (по умолчанию 500 мс) и не обещает end-to-end latency 200 мс.
[Конфигурация](docs/config.md), [установка](docs/install.md), [разработка](docs/development.md).

## Репозиторий и документы

| Путь | Назначение |
|---|---|
| `rust/apps/`, `rust/crates/` | Текущие Host, Shell, independent emulator, общие данные и adapters |
| `rust/installer/`, `rust/tools/` | Установщик Inno Setup, проверка и выпуск для Windows |
| `dotnet/src/`, `dotnet/tests/`, `dotnet/installer/` | Legacy .NET reference/build compatibility и исходный MSI |
| `shared/icem-addin/` | Единственный сохранённый net48 AddIn producer, tests и provenance tooling |
| `shared/contracts/`, `shared/catalogs/{host,emulator}/`, `shared/assets/` | Единственные frozen common inputs; Host/emulator catalogs имеют отдельное владение |
| `rust/contracts/` | Действующий OpenAPI и исторический pinned route inventory |
| `rust/migration/` | Неизменный source manifest и exact-hash legacy divergence ledger |
| `specs/` | Wire/config contracts и legacy спецификации с явным current-status override |
| `docs/`, `rust/docs/` | Текущие runbooks и исторические отчёты этапов |

- [Rust workspace и карта документов](rust/README.md)
- [Архитектура](docs/architecture.md), [API](rust/docs/API_SPEC.ru.md), [ACE wire](PROTOCOL.md)
- [Релизный процесс](docs/release.md), [план/критерии миграции](rust/docs/MIGRATION_PLAN.ru.md)
- [C1–C10 history и C11 retirement](docs/LEGACY_REFACTORING_C11.ru.md)
- [Source audit](rust/docs/SOURCE_AUDIT.ru.md), [спецификации](specs/INDEX.yaml)

Лицензия: TBD; distribution terms требуют отдельного release решения.

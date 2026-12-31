# iCem Data Monitor — Rust workspace

**[Установка 0.2.0-beta.3 на Windows x64](docs/BETA_STATION.ru.md)**. Для `*-external-Setup.exe`
положите в папку `addin` рядом с EXE исходные DLL и манифест из комплекта
`turnkey-sdk-addin-7d7c840`. [Единый EXE](../docs/release.md) можно собрать
на машине с iCem SDK без повторной компиляции Rust.

**Переход с C# MSI, замена незарегистрированного AddIn и полное удаление
стирают данные Data Monitor без резервного копирования.** При ремонте
зарегистрированной версии Rust Inno Setup рабочие настройки сохраняются.

[Профили станции, сертификаты, автозапуск и восстановление после сбоя](docs/STATION_RECOVERY.ru.md)

После первого запуска новой станции работает только OPC UA.
Для клиента укажите `opc.tcp://ИМЯ-СТАНЦИИ:4840/`, Anonymous, None.
Остальные службы включаются в Shell.

Текущий application workspace: Rust Host, GPUI Shell и независимый Rust emulator.
Согласованный software scope и N+1 v1.7 реализованы; Windows final-head CI,
real SDK/AddIn, hardware/operator/visual acceptance и production cutover —
отдельные gates. Имена `icem-host-dev.exe`, `icem-shell-dev.exe`,
`icem-emulator-engine-dev.exe` сохранены.
`icem-emulator-dev` — только template-based FLECS preview без COM/LAN/UI;
он не является штатным standalone приложением. [Общий README](../README.md).

## Архитектура

Vendor iCem.exe + net48 AddIn остаются: AddIn — единственный writer MMF layout5.
Физическая станция либо самостоятельный emulator подают COM FLECS/LAN ACE в iCem.
Для COM emulator используется внешняя пара драйвера com0com; для LAN — Npcap.
Serial Tee/Com0ComMonitor и 21 dormant REST route retired в
[C11](../docs/LEGACY_REFACTORING_C11.ru.md); драйвер com0com KEEP.
Пассивный Host sniffer обслуживает диагностику и MMF не пишет.

Единственный acquisition 200 мс публикует immutable typed `Arc<Snapshot>` для
Modbus, Web, MQTT, OPC UA и OPC DA sidecar. Запросы потребителей не читают MMF.
Host не запускает и не завершает emulator. Legacy .NET assemblies сохранены для
reference/build compatibility. [Подробная архитектура](../docs/architecture.md).

## Сборка

Windows x64, PowerShell7.6 (.NET 10), Rust1.99.1 (rust-toolchain.toml), MSVC/Windows SDK.
Из `rust/`:

```powershell
cargo fetch --locked
cargo fmt --all --check
cargo check --release --workspace --all-targets --locked --offline
cargo test --release --workspace --locked --offline
cargo clippy --release --workspace --all-targets --locked --offline -- -D warnings
cargo build --release --locked --offline -p icem-host-app -p icem-shell-app -p icem-emulator-app -p icem-opc-da-sidecar
pwsh -NoProfile -File tools/Verify-Scaffold.ps1 -RequireCompleteBaseline
```

Default UI launch использует release layout с `assets/` и
`emulator/templates/`; `cargo build` сам не раскладывает эти sidecars.
Роль `emulator` в пакете и `Start-Emulator.ps1` запускают `icem-emulator-engine-dev.exe`.

Toolchain pin един для workspace/CI; Edition2024, resolver3.
Application/shared crates запрещают unsafe; единственная собственная native
граница — [ADR0001](docs/adr/0001-win32-read-boundary.ru.md).
После fetch Rust checks работают offline; browser checks используют npm lockfile.
Linux tests не являются Windows runtime/UI acceptance.

## Установщик Inno Setup для Windows

Для сборки с внешним AddIn потребуются полная история Git, .NET SDK 10 и
Inno Setup 6.7.4. В чистой рабочей копии на машине с
[профилем ICU 26100](docs/ORDINAL_PROVIDERS_2026-11-11.ru.md) выполните из корня репозитория

```powershell
pwsh -NoProfile -File .\rust\tools\Build-WindowsRelease.ps1 -Version 0.2.0 -OrdinalProvider icu-26100 -ExternalAddin
```

В `dist/rust/` появятся `*-Setup.exe` и контрольная сумма SHA-256. ZIP служит
для проверки и локальной сборки единого EXE. Для включения AddIn в пакет
нужен iCem SDK либо проверенный комплект DLL и манифеста.
[Порядок сборки](installer/README.md) и [настройка внешнего доступа](docs/STATION_RECOVERY.ru.md).

Общий OPC Runtime MSI и его lifecycle tooling принадлежат `shared/opc-runtime/`,
а не application installer Rust. Эта стадия описана в [отчёте о структуре](docs/REPOSITORY_LAYOUT_REORGANIZATION_2026-11-10.ru.md).

## Комплектация из закрытого выпуска AddIn

Для новых сборок основной репозиторий принимает готовый пакет
`boogy777-lgtm/iCemDataMonitor-AddIn`. Открытый снимок `shared/icem-addin`
сохранён для исторических проверок, тестов .NET и воспроизведения старых версий.
В закрытом репозитории создают выпуск `addin-vX.Y.Z`. В нём должны быть
`AddIn-win-x64.zip`, `AddIn-win-x64.zip.sha256` и `addin.lock.json`.
В ZIP допускаются ровно два файла, DLL и манифест. Библиотеки SDK остаются
на выделенной машине. Версия AddIn не зависит от версии Host.

Скачайте файлы выбранного выпуска в отдельную папку вне рабочей копии.
Возьмите SHA-256 файла `addin.lock.json` из сводки проверенного задания выпуска
AddIn. Не вычисляйте ожидаемую сумму по только что скачанному файлу.
Переменные `$zip` и `$sha256` относятся к [архиву Rust](../docs/release.md).
На доверенной Windows-машине выполните из чистой копии соответствующего коммита Rust

```powershell
$component = @{
    AddinReleaseDirectory = 'D:\delivery\component'
    AddinTag = 'addin-v1.0.0'
    AddinLockSha256 = Read-Host 'SHA-256 addin.lock.json из журнала выпуска AddIn'
}
.\rust\tools\Complete-WindowsBeta.ps1 -Archive $zip -Sha256 $sha256 @component -VerifyOnly
.\rust\tools\Complete-WindowsBeta.ps1 -Archive $zip -Sha256 $sha256 @component
```

Команда проверяет владельца, тег, контрольные суммы, состав архива, происхождение
DLL, архитектуру AMD64, .NET Framework 4.8, перечень ссылок SDK и MMF layout 5.
При смене разметки требуется согласовать писатель, декодер и проверку выпуска.
Реальные сигналы проверяют по [методике приёмки](docs/BETA_STATION.ru.md).
Сборка с закрытым компонентом и её журналы остаются в закрытом контуре.
Ранее выпущенная `beta.2` принимает только свою исходную пару файлов.
При комплектации её архива применяют отдельный сценарий закрытого репозитория.

## Документы и статус

- [Текущий software status](docs/IMPLEMENTATION_STATUS.ru.md)
- [N+1 v1.7 tracker/evidence](docs/NPLUS1_TRACKER.ru.md)
- [Архитектура модулей](docs/ARCHITECTURE.ru.md) и [критерии миграции](docs/MIGRATION_PLAN.ru.md)
- [Parity matrix / acceptance](docs/PARITY_MATRIX.ru.md)
- [MMF, Modbus, gRPC, REST, CLI и Windows IPC](docs/API_SPEC.ru.md)
- [MQTT](docs/MQTT_P6.ru.md), [OPC UA](docs/OPCUA_P7A.ru.md), [OPC DA](docs/OPCDA_P7B.ru.md)
- [GPUI desktop history](docs/DESKTOP_STATUS.ru.md), [hardware acceptance](docs/HARDWARE_ACCEPTANCE.ru.md)
- [Конфиг](../docs/config.md), [разработка](../docs/development.md), [релиз](../docs/release.md)
- [CI routing/gates](docs/CI_CD.ru.md), [validation history](docs/VALIDATION.ru.md)
- [Source audit history](docs/SOURCE_AUDIT.ru.md), [manifest](migration/source-manifest.json), [legacy ledger](migration/legacy-divergences.json)
- [Current OpenAPI](contracts/http/openapi.json), [pinned route inventory](contracts/http/route-inventory.json)

Этапные E1–E24/D22/M0–M8 отчёты сохраняют факты на своих commits. Их старые
NEXT/PARTIAL/future формулировки не определяют текущий coding backlog.
Для проверки конкретной бета-версии на станции используйте
[методику испытаний на двух компьютерах](docs/BETA_STATION.ru.md).
Frozen proto/SPA/assets/source-manifest/desktop inventory не переписываются.
Лицензия TBD; distribution terms — отдельное release решение.

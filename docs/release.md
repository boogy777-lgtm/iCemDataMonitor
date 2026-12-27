# Релизный процесс

Software implementation и [N+1 v1.7](../rust/docs/NPLUS1_TRACKER.ru.md) завершены.
Release acceptance — отдельная проверка: exact-head Windows CI, реальный SDK-built
AddIn, загрузка в iCem, hardware/operator/visual walkthrough и distribution terms.
Сборка Rust предназначена для стенда. Имена `*-dev.exe` сохранены.

## Rust Windows release

[Полный runbook](../rust/installer/README.md), workflow
`.github/workflows/rust-windows-release.yml` (фактический файл workflow — источник
параметров). Сборка из корня:

```powershell
pwsh -NoProfile -File .\rust\tools\Build-WindowsRelease.ps1 -Version 0.1.0
```

Для сборки нужны Windows x64, PowerShell 7.6, MSVC, Windows SDK, закреплённый Rust,
.NET SDK, Inno Setup 6.7.4 и настоящий iCem SDK либо проверенный AddIn.
В Actions можно указать `addin_run_id` успешной сборки из `rust-addin-build`.

Параметр `next` выбирает следующий номер исправления среди `rust-vX.Y.Z`.
Можно задать более высокую версию вручную. В `dist/rust/` формируются
`*-windows-x64-Setup.exe` и `.exe.sha256`. ZIP используется для проверки
состава и запуска программ. Ветка Rust выпускает один установщик Inno Setup.
Старый MSI для .NET и отдельный OPC Runtime собираются своими процессами.
Установка, восстановление, обновление и удаление проверяются в CI на
изолированных тестовых пакетах. Реальный AddIn обязателен для выпуска.
Публикация черновика через `publish` разрешена процессом только в закрытом репозитории.

## Evidence перед merge/release

Успешный предыдущий N+1 [run40253303600](https://github.com/boogy777-lgtm/iCemDataMonitor/actions/runs/40253303600)
относится к предыдущему head. Для слияния C11 необходимы публикация exact commit и успешные обязательные
Windows jobs; актуальный verdict — в [PR44](https://github.com/boogy777-lgtm/iCemDataMonitor/pull/44). Нельзя объявлять новый head
проверенным по старому run. [C11](LEGACY_REFACTORING_C11.ru.md) фиксирует source
retirement; manifest/ledger сохраняют настоящую provenance.

## Legacy reference release

`dotnet/installer/build-msi.ps1`, root `VERSION`, `.github/workflows/release.yml`
и legacy `v*` сохранены как отдельный reference/build path. Версия старого builder
читается из `VERSION`, override — `-MsiVersion X.Y.Z`. Итоговый MSI, build log
и имеющиеся установщики runtime собираются в `dist/legacy/`; `-OutputDir`
задаёт другой каталог (относительный путь — от корня репозитория). Каталог
выдачи сохраняется при cleanup, в том числе внутри `bin/obj`; `installer/stage`
зарезервирован для staging. Legacy сохраняет разрешённый downgrade, скрытую
ARP-регистрацию и отдельную передачу runtime; автоматический ProductCode есть
у обоих семейств. Uninstall удаляет только принадлежащие MSI файлы, сохраняя
пользовательские данные.

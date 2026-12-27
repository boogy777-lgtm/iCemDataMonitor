# Спецификация API миграции — v0.1

**Текущий статус, 26 октября 2026:** согласованный software scope и N+1 v1.7
реализованы; [tracker](NPLUS1_TRACKER.ru.md) содержит точные checkpoints.
Hardware/operator/visual/real SDK/release acceptance и production cutover
проверяются отдельно. Слияние C11 требует полного Windows CI exact head; verdict — в
[PR44](https://github.com/boogy777-lgtm/iCemDataMonitor/pull/44).
Ниже сохранены исторические критерии/инкрементальные facts: старые NEXT/PARTIAL
не являются текущим coding backlog. [Retirement C11](../../docs/LEGACY_REFACTORING_C11.ru.md):
21 dormant route RETIRED, active OpenAPI неизменён; com0com driver KEEP.

Статус: контракт переноса pinned baseline; актуальное software-состояние — IMPLEMENTATION_STATUS и NPLUS1_TRACKER. Полный parity gate остаётся открыт.
Источник каждого пункта — корень исходного репозитория на `96e2206562c9389d1543095232115d81eae4b692`.
Имена DLL, API routes, package/service/method, field numbers, pipe/event names и
значения байтов сохраняются. Нового C ABI для DLL не требуется.

## 1. .NET AddIn → Rust: Bus v5

| Параметр | Контракт |
|---|---|
| Producer | Burservis.iCem.DataMonitor.dll, net48, внутри iCem.exe |
| Mapping | `Global\iCemDataMonitorBus_v1` |
| Mutex | `Global\iCemDataMonitorBusMutex_v1` |
| Backing file | `C:\ProgramData\Halliburton\iCem\DataMonitoring\Data.dat` |
| Доступ host | Read-only; создание/миграция producer-файла и запись принадлежат AddIn |
| Снимок | Lock native mutex ≤500 ms → copy всего файла → unlock → decode owned bytes |
| Версия | magic STNB, protocol=1, layout=5; default N=10001 |
| Геометрия | 650 ≤ N ≤65535; точный размер 64+2N bytes; default 20066 bytes |

Захват и освобождение mutex на одном OS thread; await внутри владения не допускается.
Abandoned mutex учитывается как acquired по baseline, но captured image обязательно
проверяется. Timeout возвращает last-good как stale, либо отсутствие данных, если
good snapshot ещё не было. Отсутствующий Data.dat не создаётся host. При удалении
подложки закрывается старый mapping, после нового producer-файла выполняется reopen.
AccessDenied не «лечится» изменением DACL или запуском с повышенными правами.
См. D09: некоторые текущие ошибки не выставляют stale; это отдельная characterization-задача.

| Offset bytes | Тип | Значение |
|---|---|---|
| 0..3 | 4 bytes | ASCII STNB (u32 LE 0x424e5453) |
| 4..5 | u16 LE | protocol=1 |
| 6..7 | u16 LE | layout=5 |
| 8..9 | u16 LE | register count N |
| 10..17 / 19..26 / 28..35 | i64 LE | COM/LAN/RAW DateTime.UtcNow.Ticks, 100 ns с 0001-01-01 |
| 18 / 27 / 36 | u8 | producer active: истинно только при byte==1 |
| 37..40 / 41..44 / 45..48 | u32 LE | COM/LAN/RAW write counters |
| 49..61 | reserved | retired WITS header, не использовать как новую зону |
| 62..63 | reserved | не менять |
| 64..(64+2N-1) | u16 BE[N] | тела регистров, byte image Modbus |

| Регистры | Смысл | Представление |
|---|---|---|
| 0,1,2,3 | comPortActive, caseState, caseLanState, heartbeat | Отдельные 16-bit слова |
| 4..199 | COM, 98 пар | pair 4=Unix seconds int32; остальные float32 CDAB |
| 200..399 | LAN/cRIO, 100 пар | float32 CDAB |
| 400..599 | Последняя COM CSV строка, 100 пар | Позиционные float32, не символы |
| 600..10000 (default) | ace_full reserve | Нет producer, не создавать новый writer |

CDAB: `bits = low_word | high_word << 16`, каждый word хранится BE.
Float декодируется по IEEE bits; NaN payload и −0 не нормализуются в codec.
Heartbeat wrap 32000→0 формирует AddIn, host не генерирует его.
UI liveness = producer_active && max(0,(now_ticks-last_ticks)/10000)<5000.
Это отличается от raw activeFlag для Modbus mirror. Старые layout2/3/4 мигрирует
producer; Rust-reader не переписывает DLL-owned bus в новый формат.

## 2. Modbus TCP

При `modbus_on=1` станция принимает подключения на всех IPv4-интерфейсах
(`0.0.0.0`, как `IPAddress.Any` в исходном приложении). Порт задаёт `modbus_port`,
по умолчанию 502. Host не проверяет IP клиента. Локальным и внешним клиентам
доступны одинаковые операции.
Период обновления зеркала по умолчанию 500 мс, диапазон 200–500 мс.
Адреса 0-based. MBAP multibyte поля BE; Transaction ID, Unit ID и protocol ID в
baseline echo. `Register file` отдельно от MMF и изначально имеет config.total;
после snapshot размер определяется N в bus header. Одновременные .NET/Rust listeners
на одном endpoint запрещены самим порядком cutover.

| FC | Операция | Условия | Ответ |
|---|---|---|---|
| 03,04 | Read holding/input | 1..125 words, start+qty≤N | byte count + u16 BE words |
| 06 | Write single | address<N, полное тело | Echo address/value |
| 16 (0x10) | Write multiple | 1..123, byteCount=2qty, start+qty≤N | Echo start/qty |
| Другой | Unsupported | — | FC|0x80, exception 01 |
| Ошибка адреса | — | Выход за текущую N | exception 02 |
| Ошибка длины/значения | — | Invalid qty/byte count | exception 03; см. D05 для исходного бага |

FC06/16 меняют **только зеркало**, никогда MMF/AddIn. Каждый tick:
1. Нет snapshot: header words 0..3 обнуляются; прочие слова удерживаются.
2. Есть snapshot: header 0..3 копируется, даже last-good/stale.
3. Stale: данные зон не перезаписываются.
4. Fresh + raw activeFlag==1: вся зона копируется без delta optimization.
5. Fresh + raw activeFlag!=1: внешние записи в зоне сохраняются.
6. Reserve не имеет mirror row: внешние записи в него сохраняются до reinitialization/shrink.

Read/write выполняются атомарно относительно операции mirror над register file.
Byte framing, fragmented TCP и malformed data имеют bounded implementation в Rust;
отклонения от небезопасных ошибок старого parser записываются в D05, не маскируются.

## 3. gRPC и gRPC-Web

Канон: `../../shared/contracts/telemetry.proto` — единственный исходник схемы для .NET и Rust; байты проверяются по pinned source manifest.
Package `icemdatamonitor.v1`, service `TelemetryService`.
Local transport: `\\.\pipe\iCemDataMonitor.Host`, HTTP/2 gRPC.
Для новой станции TCP Web выключен. При web_on=1 HTTP и gRPC-Web используют порт 8090, если его не изменил оператор.
Protobuf tags, enum numbers, oneof и reserved сохраняются; v1 не заменять REST.

| RPC | Ответ / поведение |
|---|---|
| GetStatus | HostStatus: bus/addin/heartbeat/zones/layers, console и HKCU autostart truth |
| GetRegisters | Fresh-at-call bus read; UNSPECIFIED=live 0..599, COM=4..199, LAN=200..399, RAW=400..599 |
| SubscribeMetrics | Первый полный sample, затем deltas; interval_ms≥200 после clamp; disconnected cancellation |
| SetLayer | В фактическом v1 **toggle** Modbus/Web/Sniffer/OPC; desired_state игнорируется (D04) |
| SubscribeBootStages | Replay с начала процесса, затем live stages; UI не парсит stdout |
| SetConsoleVisible | Idempotent requested state, ответ actual HostStatus |
| SetAutostart | HKCU Run iCemDataMonitorHost; ответ actual HostStatus |
| NavigateUi | WEB=1/STATUS=2; signal живому shell либо pending для следующего show |
| GetUiPrefs | Чтение station ui-theme: light=true, иначе false |
| SetUiTheme | Записать light/dark → poke shell event → вернуть заново прочитанную правду |

E9: `NavigateUi(section=0)` читает **и очищает** pending. После принятия запроса
Bridge Shell не повторяет его автоматически при ошибке/потере ответа или reconnect;
новый show задаёт новый demand. Исход потерянного ответа неопределённый, один переход
может потеряться. Queue refusal до принятия сохраняет demand. Подробная fault-политика:
[HOST_E9](HOST_E9.ru.md). Boot подписка продолжает наблюдение после READY; новый replay
заменяет старые стадии, а error/EOF очищает READY. Внешний protobuf не изменён.

GetRegisters: header 0..3 как int32 из u16, pair4 как signed Unix int32,
остальные пары float32; один элемент на base address пары. Не весь N-element словарь.
Unknown zone/layer → INVALID_ARGUMENT. Bus недоступна → UNAVAILABLE.
Metrics при невозможности чтения завершается UNAVAILABLE, не молчаливым EOS.
Web toggle — persist-only план следующего запуска; OPC DA в legacy — внешний no-op (флаг и INI не меняет). Modbus и сниффер Host запускаются и останавливаются из панели. `setAsDefault`
управляет записью конфигурации, UI обязан показывать реальные probe states.
В API нет ShutdownHost/ControlEngine, снятые поля не возвращаются.
Завершение host инициируется Windows events/tray через общий lifecycle.
Baseline anonymous closed-contour API сохраняется с default loopback binding;
новая auth-схема не вносится незаметно в совместимый API.

## 4. HTTP/REST и SPA

Машинная спецификация: `contracts/http/openapi.json`. Ровно четыре активных GET:

| Route | 200 | Ошибки/условия |
|---|---|---|
| /api/status | busOpen, addInAlive, heartbeat, comPort, lanStatus, zones, updatedAtUtc | lanStatus = reg2, не reg8 |
| /api/status/summary | busOpen, addInAlive, heartbeat, zones, layers, snifferStats nullable, updatedAtUtc | modbus/sniffer отражают actual listeners |
| /api/regs | system.scalars, zones.com/lan/raw, liveness, updatedAtUtc nullable, stale | 503 {error:"bus not available"} |
| /api/regs/history?addr=4&addr=200 | object addr-string→[{ts,v}], oldest→newest | 400 missing/odd/out-of-range; 503 history disabled |

History addr even 4..598; повторяемые query параметры, повтор одного addr создаёт
один JSON key. Каждый addr — 600 samples при 1 Hz; неизвестная история — пустой массив.
Отсутствующая history при web_on=0 проверяется **раньше** валидации addr.
`/api/regs` pair4: строка UTC `yyyy-MM-ddTHH:mm:ssZ`, kind=unix; другие pairs:
value=float, kind=float. Timestamp history, в отличие от gRPC, хранится как f32 seconds
и имеет исходную потерю точности; это нельзя исправлять незаметно.
Поля nullable и различия ISO-фоматов сохраняются. Non-finite float serialization
подлежит golden characterization (D08); не придумывать JSON NaN как новое API.

В штатном режиме web_on=0 закрывает TCP Web целиком. Локальный gRPC и чтение регистров и истории через именованный канал Shell остаются доступны. Явные диагностические параметры --web-bind и --port включают слушатель.
Config/web toggle применяется после restart. SPA файлы `web/dashboard` и маршрутизация
сохраняются; API ошибки не должны превращаться в HTML index.html.
HTTP functions из dormant inventory не публикуются автоматически.

## 5. Host CLI

Production filename сохраняется `iCemDataMonitor.Host.exe`; M0 использует другое имя.
CLI dispatch происходит до singleton/tray/listeners. stdout=одна строка чистого JSON,
diagnostics→stderr; `--start` означает launch host, ожидание READY≤30 s, затем RPC.
CLI сам не открывает MMF.

| Команда | stdout | Exit |
|---|---|---|
| snapshot | u16[600], только live words | 0 |
| get main / lan / raw | floats[98 / 100 / 100]; pair4 main reinterpreted bits | 0 |
| header | {comPortActive:0/1,caseState,caseLanState,heartbeat} | 0 |
| stop | {action:"stop",result:"signalled" или "notRunning"} | 0, idempotent |
| restart | {action:"restart",result:"restarted" или "spawned"} | 0; dead host→start |
| RPC answered but failed | stderr | 1 |
| Usage / host absent / READY timeout | stderr | 2 |

Обычный host argv: `--port N`, `--ini PATH`, `--autostart`, `--help/-h`.
Port override=0 разрешён только тестовым запуском; неизвестные flags fail-fast.
Не заменять irregular CLI timestamp representation семантически «улучшенным» числом.

## 6. Emulator API и wire

Приложение `iCemEmulator.exe` независимо от host. Local pipe
`\\.\pipe\iCemEmule.Control`: UTF-8 text/JSON, одна строка→одна JSON строка.
Request JSON поля `cmd`, `channel`, `name`, `value`, `deviceType`, `sv`.
Имена с пробелами группируются двойными кавычками в text grammar; decimal invariant.
Prefix `com.`/`lan.` в name задаёт channel. SV допускает decimal/0x, хранится uint32.

| Команды | Назначение |
|---|---|
| status / watch | Snapshot / ACK и 1 Hz status stream до disconnect |
| start com|lan / stop com|lan | Независимые каналы потока |
| set name value / get name / clear name | Ручные native overrides; LAN override до unit conversion |
| profiles / profile name / vars [channel] | Templates и текущие значения |
| ports / adapters / setport name / setadapter name | Реальные I/O endpoints |
| setequipment uint32 / setfirmware 0|1 | ACE equipment и firmware SV |
| setemulate com|lan 0|1 | Генерация/удержание значений отдельно от включения потока |
| setpreset 0..3 / setunit group [unit] | Presets / group overrides |
| help / quit | Command catalog / graceful exit с ACK до закрытия pipe |

Success envelope: `{"ok":true,"cmd":"...","data":{...}}`.
Failure: `{"ok":false,"cmd":"...","error":"..."}`.
Полный operation-specific data shape зафиксировать из IEmuControl/EmuEngineHost
golden traces M1; контракт command names и parser сохранён в baseline, не заменять
непроверенными invented DTO. Status включает `proto: 1` из CommandProcessor,
uptimeSec/pid/version/selfTest/com/lan/units/overrides из EmuEngineHost.
Malformed command не останавливает emitters; watch владеет соединением до disconnect.

CLI: `--cli <command>` обращается к живому экземпляру (0 success / 1 error / 2 usage).
`--selftest`, `--landiag <adapter>`, `--help` сохранены; без args/unknown args — UI.
COM: FLECS 32 fields / 9600 baud / 1 Hz, точный line format из ComSerialEmitter.
LAN: raw Ethernet IEEE802.3 ACE, не UDP; LLC 03 03 08/09, 152-byte frames,
SV composition/firmware и pacing (номинально 5.25 ms, исходный код округляет sleep до 5 ms) проверяются по исходному PROTOCOL.md
и AceFrameBuilder/AceLanEmitter. Таблицы equipment/units не переносить в core.

## 7. Windows IPC, tray и настройки

| Объект | Имя | Owner |
|---|---|---|
| Host singleton | Global\iCemDataMonitorHost_v1 | Host |
| Shell singleton | Global\iCemDataMonitorTray_v1 | Shell |
| Emulator singleton | Global\iCemEmulator_v1 | Emulator |
| Shell show | Local\iCemDataMonitorTray_v1_ShowWindow | Shell |
| Shell shutdown | Local\iCemDataMonitorTray_v1_Shutdown | Shell |
| Host restart | Local\iCemDataMonitorTray_v1_Restart | Host |
| Host shutdown | Local\iCemDataMonitorTray_v1_HostShutdown | Host |
| Theme changed | Local\iCemDataMonitorTray_v1_UiTheme | Shell |

Host-owned restart/shutdown — AutoReset, reset при boot, клиент только signals.
Не брать чужой singleton mutex для проверки живости: owner roles сохраняются.
Tray команды — HostCommand в icem-core; shell/CLI/tray вызывают одну политику.
Restart освобождает порты/mutex и стартует successor с прежними relevant args;
исходный graceful drain budget 1 s, successor mutex grace 15 s, CLI ready wait 30 s.

config.ini читается раз при старте, defaults из IniSchema, unknown/duplicate/missing
required keys — явная ошибка; retired keys принимаются, игнорируются, не записываются.
Миграция station.ini копированием без удаления source и без overwrite config.ini;
неудачная копия сохраняет active legacy path и диагностируется. Toggling persistence
пишет именно active path. Emulator XML принадлежит emulator, streaming defaults OFF.
Визуальный набор и lifecycle matrix перечислены в PARITY_MATRIX.ru.md.

## 8. Внутренний Rust API

Реальные стартовые контракты: `icem-bus::Snapshot::decode(&[u8])`, `Snapshot::words`,
`Snapshot::pair_bits/float_pair/unix_seconds`, `icem-core::SnapshotSource::snapshot`,
`SnapshotRead {snapshot,freshness,origin}`, `SnapshotSource::last_error`, `HostCommands::execute(HostCommand)`.
Windows MMF reader и Modbus TCP реализованы в development-инкременте.
`origin` различает Captured/Retained, не меняя legacy Stale semantics D09.
HTTP/history и необходимые SPA gRPC-Web методы перенесены: см. WEB_STATUS.ru.md.
Local gRPC pipe, boot replay и NavigateUi реализуются E5–E7; остальные control RPC и полная Windows/UI-приёмка ещё впереди. Отдельные application services эмулятора не входят
в HostCommands; общий runtime не должен знать управление cement DFB.

## Development DFB trace (E2)

Отдельный icem-dfb-dev исполняет фиксированную цементировочную сеть без I/O.
[Опции, JSON snapshot и границы](EMULATOR_E2.ru.md). Production emulator API выше
остаётся отдельной задачей. Исходный proto и 21 command не изменены.

## Development LAN trace (E3)

Отдельный icem-lan-dev формирует payload/ACE frames без hardware I/O.
[Опции, JSON/hex stdout и API-гарантии](EMULATOR_E3.ru.md). Production 21 commands
и control pipe этим EXE не заменяются.

## E10: Host capture — текущая частичная реализация

[HOST_E10](HOST_E10.ru.md) уточняет прежнее «sniffer не подключён». SetLayer(3)
использует существующую Host queue: pause/resume, desired_state игнорируется, без retry.
LayerState.sniffer отражает RUNNING. sniffer_available разрешает переключение
при рабочем или выключенном устройстве. В PAUSED дескриптор Npcap закрыт.
При сбое переключатель отменяет повторы. Во время запуска, после остановки
и при отсутствии обработчика он недоступен.
Это уточнение availability относительно legacy DI-registration; wire/proto не меняются.
Ошибка операции попадает в last_error; фоновая capture error видна, если нет ошибки
последней операции. Отсутствие трафика не означает отказ backend.
Активный /api/status/summary возвращает семь прежних snifferStats полей и additive
adapter/macLimitReached; null — capture owner не создан. Dormant REST не активирован.

E11: [первый запуск/ensure, CLI, config discovery и MSI ACL](HOST_E11.ru.md).
Shell автоматически запускает отсутствующий Host один раз; reconnect не повторяет
spawn. Строгая повреждённая конфигурация сохраняется и блокирует запуск; отсутствующая
создаётся из схемы. CLI/partial software evidence не закрывают SDK/UI/hardware gates.

## E12: управляемые логи (актуальное дополнение)

[HOST_E12](HOST_E12.ru.md) и [ADR 0008](adr/0008-managed-file-logs.ru.md):
общий файловый owner, native ON/OFF/clear для Host/Shell и независимого emulator,
сохранённая настройка, bounded rotation и безопасная частичная очистка. Frozen
proto/web/emulator contracts неизменны; internal JSON HTTP/2 control v1 доступен
только на существующем Host pipe. Mapping: 176 legacy + 6 explicit extensions,
visual parity NOT_PROVEN. P27 остаётся PARTIAL до Windows/operator/hardware gates.
Console-close/window lifecycle — следующий самостоятельный инкремент.

## E13: SetConsoleVisible owner acknowledgement

Frozen RPC v1 неизменён. SetConsoleVisible задаёт bool-состояние через очередь Host
(16, deadline 5 s), затем возвращает actual HostStatus. Отмена до исполнения
пропускает команду; timeout после начала даёт unknown outcome, без automatic retry.
SetLayer сохраняет legacy toggle. [ADR 0009](adr/0009-console-owner.ru.md).

E14: wire API/версии прежние. Async request/probe owned GPUI window и
WorkerCompletion — внутренние Rust способности; [ADR 0010](adr/0010-desktop-window-lifecycle.ru.md).


E15: [Host console X → Hide](HOST_E15.ru.md), [ADR 0011](adr/0011-host-diagnostic-window.ru.md).
Собственное диагностическое окно; frozen API и E14 сохранены. Ctrl+C относится к
окну Host, после detach родительский терминал не адресует Host. Windows/operator
результаты фиксируются по exact head; полная parity не объявляется.


E17: [типизированный application API emulator и общий watch client](EMULATOR_E17.ru.md),
[ADR 0014](adr/0014-emulator-application-api.ru.md). GPUI передаёт Command напрямую;
pipe v1 остаётся compatibility adapter, включая coercions и исторический save ACK.
Внутренний результат отделяет apply/save failure; CLI text/JSON watch получает поток,
а не только ACK. Software CI не закрывает operator/SDK/hardware gates.


E18: [типизированный Shell → Host](HOST_E18.ru.md). Проверенные параметры/status,
generated replies, общий bounded worker. Logging/dashboard JSON — следующие
границы; visual/SDK/hardware gates остаются открытыми.


## E19: внутреннее управление логами

`icem-logging::Command::{Get,SetEnabled(bool),Clear}` и typed Status/Reply проходят
через существующих Host/Shell/emulator owners. Reply: Completed/Applied/Incomplete;
ControlError: Rejected до вызова owner, Unknown при неопределённом результате.
Автоматического retry нет; GET может успешно вернуть diagnostic error.
Сериализация — только прежний local HTTP/2 `/internal/desktop/v1/logs`: GET/PUT
`{enabled:bool}`/DELETE, `{ok,data}` и ровно семь прежних status keys. Decoder требует
все типы, сохраняет enabled=null и recording ⇒ available && enabled=true.
Нативный clear имеет counts/reopened; v1 их не содержит, поэтому decoded clear=None.
Frozen protobuf, активный web API и emulator pipe grammar не меняются.
[ADR0016](adr/0016-typed-logging-api.ru.md), [E19](HOST_E19.ru.md).

Успешный v1 Set подтверждается только при enabled==requested; ON также требует
recording=true, как гарантирует owner. Противоречивый ACK становится Unknown.


E20: [типизированные ответы emulator](EMULATOR_E20.ru.md),
[ADR0017](adr/0017-typed-emulator-payloads.ru.md): 21 concrete backend payload families,
private ControlResult, typed Execution → derived GPUI View/Signal identity; JSON только
на v1 adapter/display formatting, без response roundtrip. Полные 43 E19 wire frames,
parser C# domain-shaped fixtures и mismatch/nonfinite/partial/save-failure checks.
D49: dashboard status отображает уже typed Model.host, сохраняя last-known при fault.
Dashboard REST/selftest/landiag и visual/operator/SDK/hardware gates остаются открытыми.


E21: [проверенные dashboard snapshots](DASHBOARD_E21.ru.md),
[ADR0018](adr/0018-typed-dashboard.ru.md): owned Registers/History через Shell и GPUI,
полная geometry/value/UTC/liveness validation, independent history failure и
current-selection filtering. REST/SPA/proto, appearance и 176+6 mapping прежние.
Software/exact-head Windows evidence фиксируется отдельно; physical/SDK/hardware
acceptance остаётся OPEN. Далее selftest/landiag и stdin CLI отдельными increments.


E22: [встроенный emulator --selftest](EMULATOR_E22.ru.md): полный mapping T1–T26, first-argument dispatch до startup, read-only EXE-relative emulator catalogs, isolated native TestCtl и полный i32 failCount. Windows process/release smoke tests добавлены; local Linux не доказывает Windows runtime. D22/operator/SDK/hardware gates открыты; E23 — explicit --landiag и stdin CLI.

E23/E24 current: [standalone LAN diagnostic](EMULATOR_E23.ru.md) и
[launch/default UI/stdin CLI](EMULATOR_E24.ru.md) реализованы; Linux checks
PASS, Windows exact-head CI/runtime и UI/operator/SDK/hardware acceptance отдельно.
D22 loader/encoding/Unicode остаётся кодовым backlog; прежние записи о будущих
selftest/landiag/stdin CLI — исторический статус.

[D22a LAN file recovery](EMULATOR_D22A.ru.md): production Registry/BaseProvider
не прекращают startup из-за одного ошибочного каталога; completed prefix сохраняется,
firmware читается затем. Registry diagnostics доступны startup logger; simulation
file errors silent. Strict from_json, wire/API и COM loaders не меняются.

[D22b COM catalog recovery](EMULATOR_D22B.ru.md): malformed registry DTO означает
пустой validated registry; malformed template отклоняется отдельно.
Null registry record считается ошибкой файла независимо от позиции; пустой
reference-only template допустим при documented missing-ref policy. CLI/wire/API и strict explicit file load
сохранены; encoding/Unicode вне этого инкремента.

[D22c catalog encoding](CATALOG_D22C.ru.md): COM profiles/registry, LAN simulation
variables и Host sniffer/Web catalogs читают UTF-8 по умолчанию и UTF-8/16/32 по
одному начальному BOM. Emulator service-vector registry остаётся UTF-8 stream JSON.
Внутренний `Registry::from_json` принимает уже декодированный JSON без BOM.
External wire/API, file recovery и Host size limits сохраняются; Unicode identity
matching и source-order JSON property collisions остаются отдельными задачами.

[D22d named identities](CATALOG_D22D.ru.md): emulator registry references,
profile/variable/COM override lookup и LAN simulation lookup используют единый
фиксированный BCL-derived Unicode snapshot. Original spelling, command results,
wire encodings и exact LAN manual override keys сохраняются. Windows provider
mapping проверяется исчерпывающе отдельным BCL test; Linux не является его verdict.
JSON member grammar/source-order collisions вне этого инкремента.

[D22e COM DTO assignments](CATALOG_D22E.ru.md): `simulation::template_from_str`
и file loaders сохраняют порядок повторных и case-colliding DTO properties.
Закрытые typed schemas проверяют известные assignments; reference grammar
использует exact lowercase `registry`/`index`. `template_from_json(Value, Value)`
остаётся adapter для однозначных DTO objects: уже потерянный source order и
числовые lexemes не восстанавливаются. CLI/wire и catalog recovery прежние.

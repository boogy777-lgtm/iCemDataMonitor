// TEST ONLY: inserted exclusively in the isolated, non-distributable MSI copy.
// It intentionally does not establish package/session/process trust. Never ship.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <msi.h>
#include <msiquery.h>

#include "TestOnlyDescriptorPlan.h"
#include "TestOnlyDescriptorSeeds.h"

#include <string>
#include <vector>

namespace {
bool Log(MSIHANDLE install, const wchar_t* text) {
    MSIHANDLE record = MsiCreateRecord(1);
    if (!record) return false;
    const bool ok = MsiRecordSetStringW(record, 0, L"[1]") == ERROR_SUCCESS &&
                    MsiRecordSetStringW(record, 1, text) == ERROR_SUCCESS;
    if (ok) MsiProcessMessage(install, INSTALLMESSAGE_INFO, record);
    MsiCloseHandle(record);
    return ok;
}

using namespace IcemOpcTest;
State Convert(INSTALLSTATE state) {
    switch (state) {
    case INSTALLSTATE_ABSENT: return State::absent;
    case INSTALLSTATE_LOCAL: return State::local;
    case INSTALLSTATE_UNKNOWN: return State::unchanged; // No action, only after successful MSI state query.
    default: return State::unsupported;
    }
}

Phase RequestedPhase(MSIHANDLE install) {
    const auto installed = MsiEvaluateConditionW(install, L"Installed");
    const auto remove = MsiEvaluateConditionW(install, L"REMOVE ~= \"ALL\"");
    INSTALLSTATE before, requested;
    if ((installed != MSICONDITION_TRUE && installed != MSICONDITION_FALSE) ||
        (remove != MSICONDITION_TRUE && remove != MSICONDITION_FALSE) ||
        MsiGetFeatureStateW(install, L"SharedRuntime", &before, &requested) != ERROR_SUCCESS)
        return Phase::reject;
    return Classify(installed == MSICONDITION_TRUE, remove == MSICONDITION_TRUE, Convert(before), Convert(requested));
}

bool FreshKeysAbsent() {
    const REGSAM views[] = {KEY_WOW64_32KEY, KEY_WOW64_64KEY};
    for (const auto& binding : IcemOpc::RepairBindings) {
        for (REGSAM view : views) {
            HKEY key = nullptr;
            const auto result = RegOpenKeyExW(HKEY_LOCAL_MACHINE, binding.key, 0, KEY_QUERY_VALUE | view, &key);
            if (result == ERROR_SUCCESS) RegCloseKey(key);
            if (result != ERROR_FILE_NOT_FOUND) return false;
        }
    }
    return true;
}

// The original reader checks each raw property against typed HKLM bytes in
// that view. Also reject cross-view differences for these shared AppID keys.
bool SameViews(MSIHANDLE install) {
    IcemOpc::RepairSnapshotHex values;
    if (!IcemOpc::ReadRepairSnapshot(install, values)) return false;
    for (std::size_t i = 0; i < values.size(); ++i) {
        const auto& binding = IcemOpc::RepairBindings[i];
        const auto other = binding.writerView == KEY_WOW64_32KEY ? binding.public64 : binding.public32;
        const auto expected = L"#x" + values[i];
        std::vector<wchar_t> text(expected.size() + 1);
        DWORD length = static_cast<DWORD>(text.size());
        if (MsiGetPropertyW(install, other, text.data(), &length) != ERROR_SUCCESS ||
            length != expected.size() ||
            CompareStringOrdinal(text.data(), static_cast<int>(length), expected.c_str(),
                                 static_cast<int>(length), TRUE) != CSTR_EQUAL) return false;
    }
    return true;
}

// Resolve WiX's modularized component identifier from the canonical GUID,
// checking the component's real registry view before planning any rows.
bool ResolveOwner(MSIHANDLE database, const Seed& seed, REGSAM view, std::wstring& owner) {
    PMSIHANDLE query, row, duplicate;
    PMSIHANDLE input = MsiCreateRecord(1);
    wchar_t name[73] = {};
    DWORD length = _countof(name);
    if (!input || MsiRecordSetStringW(input, 1, seed.owner) != ERROR_SUCCESS ||
        MsiDatabaseOpenViewW(database, L"SELECT `Component`, `Attributes` FROM `Component` WHERE `ComponentId` = ?", &query) != ERROR_SUCCESS ||
        MsiViewExecute(query, input) != ERROR_SUCCESS || MsiViewFetch(query, &row) != ERROR_SUCCESS ||
        MsiRecordGetStringW(row, 1, name, &length) != ERROR_SUCCESS || length == 0 ||
        MsiViewFetch(query, &duplicate) != ERROR_NO_MORE_ITEMS) return false;
    const int attributes = MsiRecordGetInteger(row, 2);
    if (attributes < 0 || ((attributes & 256) != 0) != (view == KEY_WOW64_64KEY)) return false;
    owner.assign(name, length);
    return true;
}

bool TemporaryRow(MSIHANDLE registry, std::size_t index, const std::wstring& owner) {
    const auto& binding = IcemOpc::RepairBindings[index];
    const auto id = L"IcemTestPermission" + std::to_wstring(index);
    PMSIHANDLE row = MsiCreateRecord(6);
    return row && MsiRecordSetStringW(row, 1, id.c_str()) == ERROR_SUCCESS &&
        MsiRecordSetInteger(row, 2, 2) == ERROR_SUCCESS && // HKLM
        MsiRecordSetStringW(row, 3, binding.key) == ERROR_SUCCESS &&
        MsiRecordSetStringW(row, 4, binding.value) == ERROR_SUCCESS &&
        MsiRecordSetStringW(row, 5, Seeds[index].literal) == ERROR_SUCCESS &&
        MsiRecordSetStringW(row, 6, owner.c_str()) == ERROR_SUCCESS &&
        MsiViewModify(registry, MSIMODIFY_INSERT_TEMPORARY, row) == ERROR_SUCCESS;
}

bool Prepare(MSIHANDLE install) {
    const auto phase = RequestedPhase(install);
    if (phase == Phase::reject || (phase == Phase::install && !FreshKeysAbsent())) return false;
    PMSIHANDLE database = MsiGetActiveDatabase(install);
    if (!database) return false;
    std::array<std::wstring, IcemOpc::RepairBindingCount> owners;
    std::array<Row, IcemOpc::RepairBindingCount> rows{};
    for (std::size_t i = 0; i < owners.size(); ++i) {
        INSTALLSTATE before, requested;
        if (!ResolveOwner(database, Seeds[i], IcemOpc::RepairBindings[i].writerView, owners[i]) ||
            MsiGetComponentStateW(install, owners[i].c_str(), &before, &requested) != ERROR_SUCCESS) return false;
        rows[i] = Plan(phase, Convert(before), Convert(requested));
        if (rows[i] == Row::reject) return false;
    }

    // No Registry table handle, writer properties or write-back on repair.
    if (phase == Phase::repair)
        return SameViews(install) && Log(install, L"ICEM_TEST_SNAPSHOT_VALIDATED") &&
               Log(install, L"ICEM_TEST_DCOM_REPAIR_NO_ROWS");

    PMSIHANDLE registry;
    if (MsiDatabaseOpenViewW(database, L"SELECT `Registry`, `Root`, `Key`, `Name`, `Value`, `Component_` FROM `Registry`", &registry) != ERROR_SUCCESS ||
        MsiViewExecute(registry, 0) != ERROR_SUCCESS) return false;
    for (std::size_t i = 0; i < rows.size(); ++i) {
        if (rows[i] == Row::temporary && !TemporaryRow(registry, i, owners[i])) return false;
    }
    return Log(install, phase == Phase::install ? L"ICEM_TEST_DCOM_INSTALL" : L"ICEM_TEST_DCOM_REMOVE");
}
} // namespace

extern "C" __declspec(dllexport) UINT __stdcall TestOnlyRepairSnapshot(MSIHANDLE install) {
    try {
        if (Prepare(install)) return ERROR_SUCCESS;
    } catch (...) {
        // Fail before InstallInitialize. Temporary rows die with this session.
    }
    Log(install, L"ICEM_TEST_SNAPSHOT_REJECTED");
    return ERROR_INSTALL_FAILURE;
}

// Models a public property changed after AppSearch, so the real reader, rather
// than AppSearch's usual overwrite, must reject it. Only the private CI copy
// schedules this action and only when its explicit test property is set.
extern "C" __declspec(dllexport) UINT __stdcall TestOnlyTamperSnapshot(MSIHANDLE install) {
    wchar_t mode[32] = {};
    DWORD length = _countof(mode);
    if (MsiGetPropertyW(install, L"ICEM_TEST_TAMPER", mode, &length) != ERROR_SUCCESS) return ERROR_INSTALL_FAILURE;
    const std::wstring input(mode, length);
    const wchar_t* replacement = nullptr;
    if (input == L"missing") replacement = L"";
    else if (input == L"tamper") replacement = L"#x00";
    else if (input == L"odd") replacement = L"#x123";
    else if (input == L"injection") replacement = L"#x00\" OTHER=1";
    else return ERROR_INSTALL_FAILURE;
    if (MsiSetPropertyW(install, IcemOpc::RepairBindings[0].public32, replacement) != ERROR_SUCCESS ||
        !Log(install, L"ICEM_TEST_SNAPSHOT_TAMPERED")) return ERROR_INSTALL_FAILURE;
    return ERROR_SUCCESS;
}

#pragma once
#include "../OpcRepairSnapshot.h"

// TEST ONLY. The fixture checks the compiled bindings, owners and exact bytes
// against the native source inventory and the unmodified MSI Registry table.
// Nothing from AppSearch, user input, or existing registry values is inserted.
namespace IcemOpcTest {
constexpr wchar_t Access[] = L"#x010004804800000054000000000000001400000002003400020000000000140003000000010100000000000512000000000018000300000001020000000000052000000020020000010100000000000512000000010100000000000512000000";
constexpr wchar_t Launch[] = L"#x01000480480000005400000000000000140000000200340002000000000014000B000000010100000000000512000000000018000B00000001020000000000052000000020020000010100000000000512000000010100000000000512000000";
constexpr wchar_t Enumerator[] = L"{4695E177-FFA9-6706-9772-290B37AD1438}";
constexpr wchar_t Category[] = L"{39F22912-1A3C-C44E-EF19-778291394A31}";
struct Seed {
    const wchar_t* owner;
    const wchar_t* literal;
};
constexpr Seed Seeds[] = {
    {Enumerator, Access}, {Enumerator, Launch}, {Category, Access}, {Category, Launch}
};
static_assert(sizeof(Seeds) / sizeof(Seeds[0]) == IcemOpc::RepairBindingCount,
              "Every AppID permission must have exactly one native seed");
} // namespace IcemOpcTest

#include "keyNames.hpp"

#include <linux/input-event-codes.h>

#include <algorithm>
#include <array>

namespace {
  constexpr std::array allKeys = std::to_array<KeyName>({
#include "keyNames.inc"
  });
  static_assert(std::ranges::is_sorted(allKeys, {}, &KeyName::name), "find() searches by halves!");
  static_assert(std::ranges::all_of(allKeys, [](const KeyName& key) -> bool { return key.code <= KEY_MAX; }));
} // namespace

std::span<const KeyName> KeyNames::getAll() { return allKeys; }

std::optional<uint16_t> KeyNames::find(std::string_view name) {
  const KeyName* const found = std::ranges::lower_bound(allKeys, name, {}, &KeyName::name);
  if((found == allKeys.end()) || (found->name != name)) { return std::nullopt; }
  return found->code;
}

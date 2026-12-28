#pragma once
#include <filesystem>
#include <map>

#include "remoteMap.hpp"

/// @brief The buttons of every *.map file in a directory.
class MapStore final {
public:
  explicit MapStore(std::filesystem::path mapDirectory);

  /// @brief Reads the directory again and logs what it holds.
  /// @details A file with an error keeps the buttons read from it before, so a mistake in an edit
  /// does not silence a working remote. A button two files list belongs to the first by name.
  void reload();

  /// @brief Looks up a button.
  /// @return Its action, valid until the next `reload`; `nullptr` when no map lists it.
  [[nodiscard]] const KeyAction* find(const ButtonCode& code) const;

private:
  std::filesystem::path directory;
  std::map<std::filesystem::path, RemoteMap> files;
  RemoteMap buttons;
};

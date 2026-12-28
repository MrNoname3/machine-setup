#include "mapStore.hpp"

#include <expected>
#include <format>
#include <iostream>
#include <string>
#include <utility>

MapStore::MapStore(std::filesystem::path mapDirectory) :
  directory(std::move(mapDirectory)) {}

void MapStore::reload() {
  std::map<std::filesystem::path, RemoteMap> current;
  for(const std::filesystem::directory_entry& entry : std::filesystem::directory_iterator(directory)) {
    const std::filesystem::path& path = entry.path();
    if((path.extension() != ".map") || path.filename().string().starts_with('.')) { continue; }
    std::expected<RemoteMap, std::string> loaded = RemoteMaps::load(path);
    if(loaded) {
      current.emplace(path, std::move(*loaded));
      continue;
    }
    const auto previous = files.find(path);
    const bool hasPrevious = previous != files.end();
    std::cerr << std::format("{} ({})\n", loaded.error(), hasPrevious ? "its previous buttons stay" : "file skipped");
    if(hasPrevious) { current.insert(*previous); }
  }
  files = std::move(current);

  buttons.clear();
  for(const auto& [path, map] : files) {
    for(const auto& [code, action] : map) {
      if(!buttons.emplace(code, action).second) {
        std::cerr << std::format("{}: {} is in an earlier map already\n", path.string(), code.toString());
      }
    }
  }
  std::cerr << std::format("{} buttons from {} maps\n", buttons.size(), files.size());
}

const KeyAction* MapStore::find(const ButtonCode& code) const {
  const auto found = buttons.find(code);
  return (found == buttons.end()) ? nullptr : &found->second;
}

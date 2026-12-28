// ir-remote: presses keys for the buttons of infrared remotes, received by a YS-IRTM module on a
// serial port. A button no map lists is logged with its code, which is how a new map is made.
#include <cstdint>
#include <cstdlib>
#include <exception>
#include <expected>
#include <iostream>
#include <span>
#include <string>
#include <string_view>

#include "daemon.hpp"
#include "keyboard.hpp"
#include "remoteMap.hpp"

namespace {
  constexpr int exitUsage = 2;

  int checkMaps(std::span<char* const> paths) {
    int status = EXIT_SUCCESS;
    for(const char* const path : paths) {
      const std::expected<RemoteMap, std::string> map = RemoteMaps::load(path);
      if(!map) {
        std::cerr << map.error() << '\n';
        status = EXIT_FAILURE;
      }
    }
    return status;
  }
} // namespace

int main(int argc, char** argv) {
  try {
    const std::span<char* const> arguments = std::span<char* const>(argv, static_cast<size_t>(argc)).subspan(1U);
    if((arguments.size() >= 2U) && (std::string_view(arguments[0]) == "--check")) { return checkMaps(arguments.subspan(1U)); }
    if(arguments.size() != 2U) {
      std::cerr << "usage: ir-remote DEVICE MAPDIR\n       ir-remote --check MAP...\n";
      return exitUsage;
    }
    UinputKeyboard keyboard;
    Daemon(arguments[0], arguments[1], keyboard).run();
    return EXIT_SUCCESS;
  } catch(const std::exception& error) {
    std::cerr << error.what() << '\n';
    return EXIT_FAILURE;
  }
}

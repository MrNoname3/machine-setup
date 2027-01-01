// ambient-light: shows the colours of the screen's edges on an LED strip behind it, which a
// microcontroller on a serial port drives.
#include <cstdint>
#include <cstdlib>
#include <exception>
#include <expected>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <optional>
#include <span>
#include <stdexcept>
#include <string>
#include <string_view>

#include "daemon.hpp"
#include "drmScreen.hpp"
#include "lightMixer.hpp"
#include "options.hpp"

namespace {
  constexpr int exitUsage = 2;

  void writeScreenshot(const std::filesystem::path& path) {
    const std::optional<Picture> picture = DrmScreen().read();
    if(!picture) { throw std::runtime_error("the screen is off"); }
    std::ofstream file(path, std::ios::binary);
    file << "P6\n"
         << Picture::width << ' ' << Picture::height << "\n255\n";
    for(uint32_t row = 0U; row < Picture::height; row++) {
      for(uint32_t column = 0U; column < Picture::width; column++) {
        const Rgb& pixel = picture->at(column, row);
        for(const uint8_t channel : { pixel.red, pixel.green, pixel.blue }) { file.put(static_cast<char>(channel)); }
      }
    }
    if(!file.flush()) { throw std::runtime_error(path.string() + ": cannot be written"); }
  }
} // namespace

int main(int argc, char** argv) {
  try {
    const std::span<char* const> arguments = std::span<char* const>(argv, static_cast<size_t>(argc)).subspan(1U);
    if((arguments.size() == 2U) && (std::string_view(arguments[0]) == "--screenshot")) {
      writeScreenshot(arguments[1]);
      return EXIT_SUCCESS;
    }
    const std::expected<Options, std::string> options = Options::parse(arguments);
    if(!options) {
      std::cerr << options.error() << '\n'
                << Options::usage;
      return exitUsage;
    }
    DrmScreen screen;
    LightMixer mixer(options->layout, options->light);
    Daemon(options->device, screen, mixer).run();
    return EXIT_SUCCESS;
  } catch(const std::exception& error) {
    std::cerr << error.what() << '\n';
    return EXIT_FAILURE;
  }
}

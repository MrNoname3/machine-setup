#pragma once
#include <filesystem>

#include "buttonCode.hpp"
#include "doublePress.hpp"
#include "holdRepeater.hpp"
#include "keyboard.hpp"
#include "mapStore.hpp"
#include "uniqueFd.hpp"

/// @brief Presses the keys of the buttons the receiver reports.
/// @details Sleeps until the serial port, the map directory (inotify), a signal or a repeated press
/// needs it. SIGHUP reads the maps again; SIGTERM and SIGINT end `run`.
class Daemon final {
public:
  /// @brief Opens the port and reads the maps. Blocks the signals above for the calling thread.
  /// @param serialDevice The receiver's serial port.
  /// @param mapDirectory The directory of the *.map files.
  /// @param keySink Where the keys go; has to outlive the daemon.
  Daemon(const std::filesystem::path& serialDevice, const std::filesystem::path& mapDirectory, KeySink& keySink);

  /// @brief Runs until a signal ends it or the receiver is unplugged.
  void run();

private:
  [[nodiscard]] int getPollTimeout() const;
  [[nodiscard]] bool readSerial(Clock::time_point now);
  [[nodiscard]] bool readSignal();
  void readMapChanges();
  void onButton(const ButtonCode& code, Clock::time_point now);

  UniqueFd signals;
  UniqueFd mapChanges;
  UniqueFd serial;
  MapStore maps;
  KeySink& sink;
  ButtonCodeReader reader;
  HoldRepeater repeater;
  DoublePress doublePress;
  KeyAction lastAction; // A copy, as a reload may drop the button while its presses are still due.
};

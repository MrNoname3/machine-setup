#include "daemon.hpp"

#include <fcntl.h>
#include <poll.h>
#include <sys/inotify.h>
#include <sys/signalfd.h>
#include <termios.h>

#include <algorithm>
#include <array>
#include <cerrno>
#include <chrono>
#include <csignal>
#include <cstddef>
#include <cstdint>
#include <format>
#include <iostream>
#include <optional>
#include <span>
#include <stdexcept>
#include <string>
#include <system_error>

namespace {
  constexpr speed_t receiverSpeed = B9600;

  [[noreturn]] void throwErrno(const std::string& what) {
    throw std::system_error(errno, std::generic_category(), what);
  }

  UniqueFd openSignals() {
    sigset_t handled{};
    sigemptyset(&handled);
    for(const int signal : std::array{ SIGHUP, SIGTERM, SIGINT }) { sigaddset(&handled, signal); }
    const int error = ::pthread_sigmask(SIG_BLOCK, &handled, nullptr);
    if(error != 0) { throw std::system_error(error, std::generic_category(), "pthread_sigmask"); }
    return { ::signalfd(-1, &handled, SFD_CLOEXEC | SFD_NONBLOCK), "signalfd" };
  }

  // The directory is watched, not its files: editors and Ansible replace a file by renaming a new
  // one over it.
  UniqueFd watchDirectory(const std::filesystem::path& directory) {
    UniqueFd watch(::inotify_init1(IN_CLOEXEC | IN_NONBLOCK), "inotify");
    constexpr uint32_t changes = IN_CLOSE_WRITE | IN_MOVED_TO | IN_MOVED_FROM | IN_DELETE | IN_ONLYDIR;
    if(::inotify_add_watch(watch.get(), directory.c_str(), changes) < 0) { throwErrno(directory.string()); }
    return watch;
  }

  UniqueFd openSerial(const std::filesystem::path& device) {
    UniqueFd port(::open(device.c_str(), O_RDONLY | O_NOCTTY | O_NONBLOCK | O_CLOEXEC), device.string());
    termios settings{};
    if(::tcgetattr(port.get(), &settings) < 0) { throwErrno(device.string()); }
    ::cfmakeraw(&settings);
    settings.c_cflag |= static_cast<tcflag_t>(CREAD | CLOCAL);
    if((::cfsetspeed(&settings, receiverSpeed) < 0) || (::tcsetattr(port.get(), TCSAFLUSH, &settings) < 0)) {
      throwErrno(device.string());
    }
    // tcsetattr succeeds when any of the settings took effect, so the speed is read back.
    if((::tcgetattr(port.get(), &settings) < 0) || (::cfgetispeed(&settings) != receiverSpeed)) {
      throw std::runtime_error(device.string() + ": the port does not take 9600 baud");
    }
    return port;
  }
} // namespace

// The watch is set before the maps are first read, so no change falls between the two.
Daemon::Daemon(const std::filesystem::path& serialDevice, const std::filesystem::path& mapDirectory, KeySink& keySink) :
  signals(openSignals()),
  mapChanges(watchDirectory(mapDirectory)),
  serial(openSerial(serialDevice)),
  maps(mapDirectory),
  sink(keySink) {
  maps.reload();
}

void Daemon::run() {
  std::array waits = std::to_array<pollfd>({
      { .fd = serial.get(), .events = POLLIN, .revents = 0 },
      { .fd = mapChanges.get(), .events = POLLIN, .revents = 0 },
      { .fd = signals.get(), .events = POLLIN, .revents = 0 },
  });
  while(true) {
    if(::poll(waits.data(), waits.size(), getPollTimeout()) < 0) {
      if(errno == EINTR) { continue; }
      throwErrno("poll");
    }
    const Clock::time_point now = Clock::now();
    // Before the buttons, so that one pressed after a change gets its new key.
    if(waits[1].revents != 0) { readMapChanges(); }
    if((waits[0].revents != 0) && !readSerial(now)) {
      std::cerr << "the receiver is gone\n";
      return;
    }
    if(repeater.takeDue(now)) { sink.press(lastAction.keys); }
    if((waits[2].revents != 0) && !readSignal()) { return; }
  }
}

int Daemon::getPollTimeout() const {
  const std::optional<Clock::time_point> due = repeater.getNextDue();
  if(!due) { return -1; }
  const std::chrono::milliseconds left = std::chrono::ceil<std::chrono::milliseconds>(*due - Clock::now());
  return static_cast<int>(std::max<int64_t>(left.count(), 0));
}

bool Daemon::readSerial(Clock::time_point now) {
  std::array<uint8_t, 64U> bytes{};
  const ssize_t count = ::read(serial.get(), bytes.data(), bytes.size());
  if(count < 0) { return (errno == EAGAIN) || (errno == EINTR); }
  for(const uint8_t byte : std::span(bytes).first(static_cast<size_t>(count))) {
    const std::optional<ButtonCode> code = reader.onByte(byte, now);
    if(code) { onButton(*code, now); }
  }
  return count > 0;
}

bool Daemon::readSignal() {
  signalfd_siginfo info{};
  if(::read(signals.get(), &info, sizeof(info)) != static_cast<ssize_t>(sizeof(info))) { throwErrno("signalfd"); }
  if(info.ssi_signo != SIGHUP) { return false; }
  maps.reload();
  return true;
}

void Daemon::readMapChanges() {
  // What changed does not matter, as every map is read again. Reading the directory while a file in
  // it is replaced can miss that file, so it is read until no change came meanwhile.
  alignas(inotify_event) std::array<std::byte, 4096U> events{};
  while(::read(mapChanges.get(), events.data(), events.size()) > 0) { maps.reload(); }
}

void Daemon::onButton(const ButtonCode& code, Clock::time_point now) {
  const KeyAction* const action = maps.find(code);
  if(action == nullptr) {
    repeater.onCode(code, {}, now);
    static_cast<void>(doublePress.onCode(code, {}, now));
    std::cerr << std::format("no map lists {}\n", code.toString());
    return;
  }
  lastAction = *action;
  sink.press(lastAction.keys);
  if(doublePress.onCode(code, lastAction.doublePress, now)) { sink.press(lastAction.doublePress.keys); }
  repeater.onCode(code, lastAction.hold, now);
}

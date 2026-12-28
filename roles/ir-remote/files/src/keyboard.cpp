#include "keyboard.hpp"

#include <fcntl.h>
#include <linux/uinput.h>
#include <sys/ioctl.h>

#include <array>
#include <cerrno>
#include <ranges>
#include <string_view>
#include <system_error>

#include "keyNames.hpp"

namespace {
  constexpr std::string_view keyboardName = "ir-remote";
  static_assert(keyboardName.size() < UINPUT_MAX_NAME_SIZE);

  void check(int result, const char* what) {
    if(result < 0) { throw std::system_error(errno, std::generic_category(), what); }
  }
} // namespace

UinputKeyboard::UinputKeyboard() :
  device(::open("/dev/uinput", O_WRONLY | O_CLOEXEC), "/dev/uinput") {
  check(::ioctl(device.get(), UI_SET_EVBIT, EV_KEY), "UI_SET_EVBIT");
  // Every key, as the maps may change and the kernel takes no new key after UI_DEV_CREATE.
  for(const KeyName& key : KeyNames::getAll()) { check(::ioctl(device.get(), UI_SET_KEYBIT, key.code), "UI_SET_KEYBIT"); }
  uinput_setup setup{};
  setup.id.bustype = BUS_VIRTUAL;
  keyboardName.copy(std::data(setup.name), keyboardName.size());
  check(::ioctl(device.get(), UI_DEV_SETUP, &setup), "UI_DEV_SETUP");
  check(::ioctl(device.get(), UI_DEV_CREATE), "UI_DEV_CREATE");
}

void UinputKeyboard::press(std::span<const uint16_t> keys) {
  for(const uint16_t key : keys) { send(key, true); }
  for(const uint16_t key : std::views::reverse(keys)) { send(key, false); }
}

void UinputKeyboard::send(uint16_t key, bool isDown) const {
  std::array<input_event, 2U> events{};
  events[0].type = EV_KEY;
  events[0].code = key;
  events[0].value = isDown ? 1 : 0;
  events[1].type = EV_SYN;
  events[1].code = SYN_REPORT;
  if(::write(device.get(), events.data(), sizeof(events)) != static_cast<ssize_t>(sizeof(events))) {
    throw std::system_error(errno, std::generic_category(), "write to uinput");
  }
}

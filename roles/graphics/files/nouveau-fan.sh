#!/bin/bash
# nouveau-fan TEMP:DUTY...: run the graphics card's fan by a curve of its own,
# in place of nouveau's, which raises the speed with every degree above 40 °C.
# nouveau-fan auto: give the fan back to nouveau.
#
# The points are in rising order, in °C and percent; between two of them the
# duty is interpolated. nouveau's own protection stays: at its fan boost
# threshold (90 °C) it sets 100 % and takes the fan back.
set -euo pipefail

# How far the card has to cool before the fan slows down.
hysteresis=6

# A duty that keeps a turning fan going may not start one that stands still:
# the kick does. A fan twitching in place can read as a few hundred rpm.
kick_duty=60
stalled_rpm=600
# Rounds between two kicks, so that a fan that cannot turn is not kicked nonstop.
kick_every=30
# The duty falls by this much a round: a cold fan stops when a kick ends at once.
fall_step=2
# After a stall the duty stays this far above the one it stalled at, for this
# many rounds, by when the bearing has warmed up.
hold_step=5
hold_rounds=300

shopt -s nullglob
find_card() {
  local name
  for name in "${HWMON_ROOT:-/sys/class/hwmon}"/hwmon*/name; do
    if [[ $(<"${name}") == nouveau ]] && [[ -e ${name%/name}/pwm1 ]]; then
      card=${name%/name}
      return 0
    fi
  done
  return 1
}

# duty_at TEMP: sets duty.
duty_at() {
  local t=$1 i t0 d0 t1 d1
  duty=${duties[0]}
  for ((i = 0; i < ${#temps[@]}; i++)); do
    if ((t < temps[i])); then
      if ((i > 0)); then
        t0=${temps[i - 1]} d0=${duties[i - 1]} t1=${temps[i]} d1=${duties[i]}
        duty=$((d0 + (t - t0) * (d1 - d0) / (t1 - t0)))
      fi
      return
    fi
    duty=${duties[i]}
  done
}

# kick: sets current to the duty it leaves behind.
kick() {
  echo "${kick_duty}" >"${card}/pwm1"
  current=${kick_duty} since_kick=0
  sleep "${NOUVEAU_FAN_KICK:-4}"
}

# A card without a speed reading never counts as stalled.
stalled() {
  local rpm
  rpm=$(cat "${card}/fan1_input" 2>/dev/null) || return 1
  ((rpm < stalled_rpm))
}

if [[ ${1-} == auto ]]; then
  if find_card; then echo 2 >"${card}/pwm1_enable"; fi
  exit 0
fi

temps=() duties=()
for point in "$@"; do
  if [[ ! ${point} =~ ^([1-9][0-9]?):([1-9][0-9]?|100)$ ]] ||
    { ((${#temps[@]} > 0)) && ((BASH_REMATCH[1] <= temps[-1] || BASH_REMATCH[2] < duties[-1])); }; then
    echo "nouveau-fan: bad point \"${point}\"" >&2
    exit 2
  fi
  temps+=("${BASH_REMATCH[1]}") duties+=("${BASH_REMATCH[2]}")
done
if ((${#temps[@]} < 2)); then echo "usage: nouveau-fan TEMP:DUTY TEMP:DUTY... | auto" >&2; exit 2; fi

for ((i = 0; i < 30; i++)); do
  if find_card; then break; fi
  sleep 1
done
if [[ -z ${card-} ]]; then echo "nouveau-fan: no nouveau card with a fan" >&2; exit 1; fi

# The driver raises every duty below its minimum to it.
echo "${duties[0]}" >"${card}/pwm1_min"

current=0 since_kick=0 slow=0 hold=0 hold_left=0
while true; do
  temp=$(($(<"${card}/temp1_input") / 1000))
  mode=$(<"${card}/pwm1_enable")
  # Any other mode after the first round is nouveau's fan boost, left alone
  # until the card has cooled below the curve's last point.
  if ((mode != 1)) && ((current == 0 || temp <= temps[-1] - hysteresis)); then
    echo 1 >"${card}/pwm1_enable"
    mode=1 current=0
  fi
  if ((current == 0)); then kick; fi
  if ((mode == 1)); then
    # One slow reading may be a missed pulse; two in a row are a stall.
    if stalled; then slow=$((slow + 1)); else slow=0; fi
    if ((slow >= 2 && since_kick >= kick_every)); then
      hold=$((current + hold_step)) hold_left=${hold_rounds}
      if ((hold > kick_duty)); then hold=${kick_duty}; fi
      echo "nouveau-fan: the fan stands still at ${current} %, kicking it, then ${hold} %"
      kick
    fi
    since_kick=$((since_kick + 1))
    duty_at "${temp}"
    if ((duty < current)); then
      duty_at $((temp + hysteresis))
      if ((duty > current)); then duty=${current}; fi
    fi
    if ((hold_left > 0)); then
      hold_left=$((hold_left - 1))
      if ((duty < hold)); then duty=${hold}; fi
    fi
    if ((duty < current - fall_step)); then duty=$((current - fall_step)); fi
    if ((duty != current)); then
      echo "${duty}" >"${card}/pwm1"
      current=${duty}
    fi
  fi
  sleep "${NOUVEAU_FAN_PERIOD:-2}"
done

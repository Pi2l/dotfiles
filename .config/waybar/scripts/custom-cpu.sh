#!/bin/bash
# CPU temperature value is main and this value is diplayed
# File containing fan status (replace this with the actual path)

get_cpu_mhz_info() {
  sleep 0.1
  local cpu_mhz_values=$(grep "^[c]pu MHz" /proc/cpuinfo | awk '{print $4}')

  # Initialize variables
  local total=0
  local count=0
  local cpu_mhz_array=()

  for mhz in $cpu_mhz_values; do
    cpu_mhz_array+=("$mhz")
    total=$(echo "$total + $mhz" | bc)
    count=$((count + 1))
  done

  # Calculate average
  local average=0
  if [ "$count" -ne 0 ]; then
    average=$(echo "scale=0; $total / $count" | bc)
  fi

  # Return results
  echo "$average ${cpu_mhz_array[*]}"
}

get_freq_json_per_core() {
  local args=("$@")
  local json_text="Per-core CPU MHz values:"
  for i in "${!args[@]}"; do
    json_text=$(echo "$json_text\nCore $((i + 1)): ${args[$i]} MHz")
  done
  echo "$json_text"
}

find_hwmon_by_name() {
  local target="$1" hwmon_dir name
  for hwmon_dir in /sys/class/hwmon/hwmon*; do
    [[ -r "$hwmon_dir/name" ]] || continue
    read -r name < "$hwmon_dir/name" 2>/dev/null || continue
    if [[ "$name" == "$target" ]]; then
      echo "$hwmon_dir"
      return 0
    fi
  done
  return 1
}

find_cpu_hwmon() {
  local driver dir
  for driver in k10temp zenpower coretemp acpitz; do
    if dir=$(find_hwmon_by_name "$driver") && [[ -r "$dir/temp1_input" ]]; then
      echo "$dir"
      return 0
    fi
  done
  return 1
}

find_amd_gpu_hwmon() {
  local card vendor driver_path hwmon_dir
  for card in /sys/class/drm/card[0-9]*; do
    [[ "${card##*/}" =~ ^card[0-9]+$ ]] || continue
    [[ -r "$card/device/vendor" ]] || continue
    read -r vendor < "$card/device/vendor" 2>/dev/null || continue
    [[ "$vendor" == "0x1002" ]] || continue
    [[ -L "$card/device/driver" ]] || continue
    driver_path=$(readlink "$card/device/driver" 2>/dev/null) || continue
    [[ "${driver_path##*/}" == "amdgpu" ]] || continue

    for hwmon_dir in "$card/device/hwmon"/hwmon*; do
      if [[ -d "$hwmon_dir" ]]; then
        echo "$hwmon_dir"
        return 0
      fi
    done
  done

  find_hwmon_by_name "amdgpu"
}

find_ssd_hwmon() {
  local driver dir
  for driver in nvme drivetemp; do
    if dir=$(find_hwmon_by_name "$driver") && [[ -r "$dir/temp1_input" ]]; then
      echo "$dir"
      return 0
    fi
  done
  return 1
}

CPU_HWMON_DIR=$(find_cpu_hwmon)                         # CPU (k10temp/zenpower/coretemp/acpitz)
GPU_HWMON_DIR=$(find_amd_gpu_hwmon)                     # GPU (amdgpu hwmon)
SSD_HWMON_DIR=$(find_ssd_hwmon)                         # SSD (nvme/drivetemp hwmon)
PU_STATUS_FILE="/sys/class/power_supply/BAT0/power_now" # Power usage

celsius="℃"
watt="W"

cpu_temperature="N/A"
cpu_temp_display="N/A"
cpu_temperature_icon=""

if [[ -n "$CPU_HWMON_DIR" && -r "$CPU_HWMON_DIR/temp1_input" ]] && read -r cpu_temp_raw < "$CPU_HWMON_DIR/temp1_input" 2>/dev/null; then
  if [[ "$cpu_temp_raw" =~ ^-?[0-9]+$ ]]; then
    cpu_temperature=$(((cpu_temp_raw + (cpu_temp_raw >= 0 ? 500 : -500)) / 1000))
    cpu_temp_display="${cpu_temperature}${celsius}"
  fi
fi

result=$(get_cpu_mhz_info)

# Parse the output
average=$(echo "$result" | awk '{print $1}')
cores_freq=($(echo "$result" | cut -d' ' -f2-))

# TODO: add cpu temperature threshold
# if [[ cpu_temperature > $CPU_THRESHOLD]]; then fi

gpu_temperature="N/A"
gpu_temp_display="N/A"
gpu_freq_display="N/A"
gpu_power_display="N/A"

if [[ -n "$GPU_HWMON_DIR" ]]; then
  if [[ -r "$GPU_HWMON_DIR/temp1_input" ]] && read -r gpu_temp_raw < "$GPU_HWMON_DIR/temp1_input" 2>/dev/null; then
    if [[ "$gpu_temp_raw" =~ ^-?[0-9]+$ ]]; then
      gpu_temperature=$((gpu_temp_raw / 1000))
      gpu_temp_display="${gpu_temperature}${celsius}"
      gpu_temperature_icon=""
    fi
  fi

  if [[ -r "$GPU_HWMON_DIR/freq1_input" ]] && read -r gpu_freq_raw < "$GPU_HWMON_DIR/freq1_input" 2>/dev/null; then
    if [[ "$gpu_freq_raw" =~ ^[0-9]+$ ]]; then
      gpu_mhz=$((gpu_freq_raw / 1000000))
      gpu_freq_display="${gpu_mhz} MHz"
    fi
  fi

  gpu_power_file=""
  if [[ -r "$GPU_HWMON_DIR/power1_average" ]]; then
    gpu_power_file="$GPU_HWMON_DIR/power1_average"
  elif [[ -r "$GPU_HWMON_DIR/power1_input" ]]; then
    gpu_power_file="$GPU_HWMON_DIR/power1_input"
  fi

  if [[ -n "$gpu_power_file" ]] && read -r gpu_power_raw < "$gpu_power_file" 2>/dev/null; then
    if [[ "$gpu_power_raw" =~ ^[0-9]+$ ]]; then
      gpu_power=$(LC_ALL=C awk -v p="$gpu_power_raw" 'BEGIN {printf "%.2f", p / 1000000}')
      gpu_power_display="${gpu_power}${watt}"
    fi
  fi
fi

ssd_temperature="N/A"
ssd_temp_display="N/A"
if [[ -n "$SSD_HWMON_DIR" && -r "$SSD_HWMON_DIR/temp1_input" ]] && read -r ssd_temp_raw < "$SSD_HWMON_DIR/temp1_input" 2>/dev/null; then
  if [[ "$ssd_temp_raw" =~ ^-?[0-9]+$ ]]; then
    ssd_temperature=$(((ssd_temp_raw + (ssd_temp_raw >= 0 ? 500 : -500)) / 1000))
    ssd_temp_display="${ssd_temperature}${celsius}"
    ssd_temperature_icon=""
  fi
fi

pu_display="N/A"
if [[ -r "$PU_STATUS_FILE" ]] && read -r pu_temperature_raw < "$PU_STATUS_FILE" 2>/dev/null; then
  if [[ "$pu_temperature_raw" =~ ^[0-9]+$ ]]; then
    pu_temperature=$(((pu_temperature_raw + 500000) / 1000000))
    pu_display="${pu_temperature}${watt}"
    pu_temperature_icon="󱩘"
  fi
fi

cpu_power=$(~/.local/bin/get-cpu-energy 2>/dev/null | awk '{printf "%.2f", $1}')

# TODO: add function that composes text value according to input argument. Argument is passed based on click:
# left click -> show CPU;
# right click -> GPU;
# middle click -> SSD;

tooltip_cpu_freqs=$(get_freq_json_per_core "${cores_freq[@]}")
# Output for Waybar. Text: cpu icon cpu_temperature @ cpu_freq
echo "{\"text\": \"$cpu_temperature_icon $cpu_temp_display @$average [$cpu_power$watt]\", \"tooltip\": \"$tooltip_cpu_freqs\nCPU: $cpu_temp_display\nGPU: $gpu_temp_display @$gpu_freq_display [$gpu_power_display]\nSSD: $ssd_temp_display\nPower: $pu_display\nCPU power: $cpu_power$watt\", \"class\": \"$status\", \"icon\": \"$cpu_temperature\"}"

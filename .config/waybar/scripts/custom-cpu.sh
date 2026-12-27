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

  local name
  for hwmon_dir in /sys/class/hwmon/hwmon*; do
    [[ -r "$hwmon_dir/name" ]] || continue
    read -r name < "$hwmon_dir/name" 2>/dev/null || continue
    if [[ "$name" == "amdgpu" ]]; then
      echo "$hwmon_dir"
      return 0
    fi
  done
  return 1
}

CPU_STATUS_FILE="/proc/acpi/ibm/thermal"                # CPU
GPU_HWMON_DIR=$(find_amd_gpu_hwmon)                     # GPU (amdgpu hwmon)
SSD_STATUS_FILE="/sys/class/hwmon/hwmon3/temp1_input"   # SSD
PU_STATUS_FILE="/sys/class/power_supply/BAT0/power_now" # Power usage

if [[ -f "$CPU_STATUS_FILE" ]]; then
  cpu_temperature=$(cat $CPU_STATUS_FILE | awk '{print $2}')
  cpu_temperature_icon=""
  result=$(get_cpu_mhz_info)

  # Parse the output
  average=$(echo "$result" | awk '{print $1}')
  cores_freq=($(echo "$result" | cut -d' ' -f2-))

  # TODO: add cpu temperature threshold
  # if [[ cpu_temperature > $CPU_THRESHOLD]]; then fi

  celsius="℃"
  watt="W"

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

  if [[ -f "$SSD_STATUS_FILE" ]]; then
    ssd_temperature=$((($(cat $SSD_STATUS_FILE) + 500) / 1000))
    ssd_temperature_icon=""
  fi

  if [[ -f "$PU_STATUS_FILE" ]]; then
    pu_temperature_raw=$(cat $PU_STATUS_FILE)
    pu_temperature=$(((($pu_temperature_raw + 5) / 1000000)))
    pu_temperature_icon="󱩘"
  fi

  cpu_power=$(~/.local/bin/get-cpu-energy 2>/dev/null | awk '{printf "%.2f", $1}')

  # TODO: add function that composes text value according to input argument. Argument is passed based on click:
  # left click -> show CPU;
  # right click -> GPU;
  # middle click -> SSD;

  tooltip_cpu_freqs=$(get_freq_json_per_core "${cores_freq[@]}")
  # Output for Waybar. Text: cpu icon cpu_temperature @ cpu_freq
  echo "{\"text\": \"$cpu_temperature_icon $cpu_temperature$celsius @$average [$cpu_power$watt]\", \"tooltip\": \"$tooltip_cpu_freqs\nCPU: $cpu_temperature$celsius\nGPU: $gpu_temp_display @$gpu_freq_display [$gpu_power_display]\nSSD: $ssd_temperature$celsius\nPower: $pu_temperature$watt\nCPU power: $cpu_power$watt\", \"class\": \"$status\", \"icon\": \"$cpu_temperature\"}"
else
  echo "{\"text\": \"Error\", \"tooltip\": \"Fan status file not found\", \"class\": \"error\", \"icon\": \"❗\"}"
fi

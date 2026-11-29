#!/usr/bin/env python3
import subprocess
import re
import os
from pathlib import Path
from typing import List, NamedTuple, Optional

class DiskMetrics(NamedTuple):
    temperature: Optional[float]
    power_days: Optional[float]
    error_count: Optional[float]
    failure_prob: Optional[float]
    wear_level: Optional[float]
    size_tb: Optional[float]
    serial: str
    device: str
    name: str

def parse_number(value: str) -> Optional[float]:
    """Convert a column value to a number, None if not available.

    snapraid prints '-' for unknown values and 'SSD' in the FP column of SSDs
    (no failure estimate for SSDs).
    """
    try:
        return float(value.rstrip('%'))
    except ValueError:
        return None

def get_snapraid_output() -> str:
    """Get snapraid smart output either from command or file."""
    input_file = os.getenv('SNAPRAID_INPUT_FILE')

    if input_file:
        try:
            with open(input_file, 'r') as f:
                return f.read()
        except Exception as e:
            print(f"Error reading input file {input_file}: {e}")
            return ""
    try:
        result = subprocess.run(['sudo', 'snapraid', 'smart'], 
                              capture_output=True, 
                              text=True, 
                              check=True)
        return result.stdout
    except subprocess.CalledProcessError as e:
        print(f"Error running snapraid smart: {e}")
        return ""
def parse_disk_line(line: str) -> Optional[DiskMetrics]:
    """Parse a single disk line of the SMART table.

    Columns are Temp, Power OnDays, Error Count, FP, [Wear Level,] Size,
    Serial, Device, Disk. 'Wear Level' only exists since SnapRAID 13, so
    the columns after FP are taken from the right.
    """
    parts = line.split()
    if len(parts) not in (8, 9):
        return None
    return DiskMetrics(
        temperature=parse_number(parts[0]),
        power_days=parse_number(parts[1]),
        error_count=parse_number(parts[2]),
        failure_prob=parse_number(parts[3]),
        wear_level=parse_number(parts[4]) if len(parts) == 9 else None,
        size_tb=parse_number(parts[-4]),
        serial=parts[-3],
        device=parts[-2],
        name=parts[-1]
    )

def parse_snapraid_output(output: str) -> tuple[List[DiskMetrics], Optional[float]]:
    """Parse snapraid smart output and return list of disk metrics and array failure probability."""
    disks = []
    array_failure_prob = None

    # Disk lines are between the '-----' divider below the header and the
    # next empty line (or divider)
    in_table = False
    for line in output.split('\n'):
        stripped = line.strip()
        if stripped.startswith('---'):
            if in_table:
                break
            in_table = True
            continue
        if not in_table:
            continue
        if not stripped:
            break

        disk = parse_disk_line(stripped)
        if disk is None:
            print(f"Error parsing line: {line}")
        elif disk.device != '-' and disk.serial != '-':
            disks.append(disk)

    # Extract array failure probability
    match = re.search(r"fail in the next year is (\d+(?:\.\d+)?)%", output)
    if match:
        array_failure_prob = float(match.group(1))

    return disks, array_failure_prob

DISK_METRICS = [
    # (metric name, type, help, DiskMetrics field, multiplier)
    ('snapraid_disk_temperature_celsius', 'gauge',
     'Current temperature of the disk', 'temperature', 1),
    ('snapraid_disk_power_on_days', 'counter',
     'Total number of days the disk has been powered on', 'power_days', 1),
    ('snapraid_disk_error_count', 'counter',
     'Total number of errors detected on the disk', 'error_count', 1),
    ('snapraid_disk_failure_probability_percent', 'gauge',
     'Estimated probability of disk failure in the next year (not available for SSDs)',
     'failure_prob', 1),
    ('snapraid_disk_wear_level_percent', 'gauge',
     'SSD wear level reported by SMART', 'wear_level', 1),
    ('snapraid_disk_size_bytes', 'gauge',
     'Size of the disk in bytes', 'size_tb', 1e12),
]

def format_value(value: float) -> str:
    """Format a number, without a decimal part if it is a whole number."""
    return str(int(value)) if value == int(value) else str(value)

def generate_prometheus_metrics(disks: List[DiskMetrics], array_failure_prob: Optional[float]) -> str:
    """Generate Prometheus metrics in text format.

    Values snapraid does not know ('-', 'SSD') are left out instead of
    reported as 0.
    """
    metrics = []

    for name, metric_type, help_text, field, multiplier in DISK_METRICS:
        if metrics:
            metrics.append("")
        metrics.append(f"# HELP {name} {help_text}")
        metrics.append(f"# TYPE {name} {metric_type}")
        for disk in disks:
            value = getattr(disk, field)
            if value is not None:
                labels = f'device="{disk.device}",serial="{disk.serial}",name="{disk.name}"'
                metrics.append(f'{name}{{{labels}}} {format_value(value * multiplier)}')

    # Array failure probability
    if array_failure_prob is not None:
        metrics.append("\n# HELP snapraid_array_failure_probability_percent Probability that at least one disk will fail in the next year (SSDs not included)")
        metrics.append("# TYPE snapraid_array_failure_probability_percent gauge")
        metrics.append(f"snapraid_array_failure_probability_percent {format_value(array_failure_prob)}")
    
    return "\n".join(metrics)

def main():
    # Set the output file path
    output_dir = os.getenv('TEXTFILE_DIRECTORY', '/var/lib/prometheus/node_exporter')
    output_path = Path(output_dir) / 'snapraid_smart.prom'
    
    # Get snapraid smart output
    snapraid_output = get_snapraid_output()
    if not snapraid_output:
        print("No output from snapraid smart command or input file")
        return
    
    # Parse the output
    disks, array_failure_prob = parse_snapraid_output(snapraid_output)
    
    # Generate metrics
    metrics = generate_prometheus_metrics(disks, array_failure_prob)
    
    # Create directory if it doesn't exist
    output_path.parent.mkdir(parents=True, exist_ok=True)
    
    # Write temporary file and rename to ensure atomic writes
    temp_path = output_path.with_suffix('.prom.tmp')
    try:
        with open(temp_path, 'w') as f:
            f.write(metrics)
            f.write('\n')
        temp_path.rename(output_path)
        print(f"Successfully wrote metrics to {output_path}")
    except Exception as e:
        print(f"Error writing metrics file: {e}")
        if temp_path.exists():
            temp_path.unlink()

if __name__ == "__main__":
    main()

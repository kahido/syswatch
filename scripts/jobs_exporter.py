#!/usr/bin/env python3
"""Export the time and duration of the last successful SnapRAID SYNC and SCRUB.

snapraid-sync.sh saves them in SNAPRAID_METRICS_DIR after each successful job:
  snapraid_<job>.timestamp  Unix time the job finished
  snapraid_<job>.duration   job duration in seconds
A metric is left out if its file does not exist yet (job never succeeded).
"""
import os
from pathlib import Path
from typing import Optional

JOBS = {
    'sync': 'SnapRAID sync (or a run with no changes to sync, parity up to date)',
    'scrub': 'SnapRAID scrub',
}


def read_number(path: Path) -> Optional[int]:
    """Read an integer from a file, None if missing or invalid."""
    try:
        return int(path.read_text().strip())
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as e:
        print(f"Error reading {path}: {e}")
        return None


def generate_prometheus_metrics(metrics_dir: Path) -> str:
    """Generate Prometheus metrics in text format."""
    metrics = []

    for job, desc in JOBS.items():
        timestamp = read_number(metrics_dir / f'snapraid_{job}.timestamp')
        if timestamp is not None:
            metrics.extend([
                f"# HELP snapraid_{job}_timestamp_seconds Unix time of the last successful {desc}",
                f"# TYPE snapraid_{job}_timestamp_seconds gauge",
                f"snapraid_{job}_timestamp_seconds {timestamp}",
                ""
            ])

        duration = read_number(metrics_dir / f'snapraid_{job}.duration')
        if duration is not None:
            metrics.extend([
                f"# HELP snapraid_{job}_duration_seconds Duration of the last successful SnapRAID {job} job",
                f"# TYPE snapraid_{job}_duration_seconds gauge",
                f"snapraid_{job}_duration_seconds {duration}",
                ""
            ])

    return "\n".join(metrics)


def main():
    # Get directories from environment variables or use defaults
    metrics_dir = Path(os.getenv('SNAPRAID_METRICS_DIR', '/var/lib/snapraid-metrics'))
    output_dir = os.getenv('TEXTFILE_DIRECTORY', '/var/lib/prometheus/node_exporter')
    output_path = Path(output_dir) / 'snapraid_jobs.prom'

    # Generate metrics
    metrics = generate_prometheus_metrics(metrics_dir)

    # Create directory if it doesn't exist
    output_path.parent.mkdir(parents=True, exist_ok=True)

    # Write temporary file and rename to ensure atomic writes
    temp_path = output_path.with_suffix('.prom.tmp')
    try:
        with open(temp_path, 'w') as f:
            f.write(metrics)
        temp_path.rename(output_path)
        print(f"Successfully wrote metrics to {output_path}")
    except Exception as e:
        print(f"Error writing metrics file: {e}")
        if temp_path.exists():
            temp_path.unlink()


if __name__ == "__main__":
    main()

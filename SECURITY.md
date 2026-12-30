# Security Policy

## Supported Versions

| Version | Supported          |
| ------- | ------------------ |
| 1.x     | :white_check_mark: |

macFanControl supports Apple Silicon Macs (M1/M2/M3/M4/M5+) running macOS 13.0 or later.

## Security Model

- **Unprivileged Telemetry**: The GUI app reads SMC sensor values and fan speeds directly without elevated privileges.
- **Privileged Fan Control (`smc-helper`)**: Writing SMC fan mode and target RPM registers requires root privileges. During one-time setup, the bundled `smc-helper` CLI is configured as `root:wheel` with mode `4755` (setuid root).
- **Hardware Safeguards**:
  - `smc-helper` validates `fanId` (`0...9`) and clamps target speeds to each fan's hardware `minSpeed...maxSpeed` range.
  - Emergency thermal override boosts fans to 100% when CPU, GPU, or battery temperatures exceed configured safety limits.
  - Optional auto-reset returns fans to macOS automatic control on quit and before system sleep.

## Reporting a Vulnerability

Please report security vulnerabilities privately via **GitHub Security Advisories** in this repository rather than opening a public issue with exploit details.

Include:
- A clear description of the vulnerability and its potential impact (especially anything affecting `smc-helper` privilege boundaries).
- Steps to reproduce or a proof of concept.
- Your macOS version, Mac model/chip, and app build version.

We aim to acknowledge reports within a few days and provide a fix or mitigation plan once the issue is confirmed.

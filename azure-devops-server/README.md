# Azure DevOps Server

Installs Azure DevOps Server on a Windows Server VM: a basic single server with
SQL Server Express, IIS on port 80 and a `DefaultCollection`. Azure DevOps
Server runs only on Windows, and `onctl -a` runs shell scripts on Linux, so
`install.sh` runs on your machine and drives the VM over ssh with PowerShell.

Tried on aimax (2026-12-12): Windows Server 2025 on the `ch` provider, Azure
DevOps Server 20.0.37104.1. Install and configuration took about 20 minutes.

## Run it

```sh
# a Windows Server VM: ch.os windows, a Windows image (see TESTING-ch-windows.md in onctl)
onctl -p ch create -n ado-server
# the image's 40 GB disk is too small: VM off, grow disk.raw, VM on
#   qemu-img resize .../vms/ado-server/disk.raw 80G
VM_IP=172.20.0.2 SSH_KEY=~/.ssh/id_ed25519 ADMIN_PASSWORD='...' ./install.sh
```

Then `http://VM_IP/DefaultCollection`, signed in as `adoadmin` with that password.

## Air-gapped

Download beforehand and upload with the script:

- `ADO_ISO`: the Azure DevOps Server ISO
- `SQLEXPRESS_EXE`: `SQLEXPR_x64_ENU.exe` (configuration otherwise downloads it)

## Things that bit

- **Disk:** C: needs about 25 GB free. The script extends C: into space added
  on the host, but a Recovery partition right after C: blocks that: remove it
  first (`reagentc /disable`, then `Remove-Partition`).
- **DPAPI:** over a key-based ssh login Windows has no DPAPI master key, and
  `tfsconfig` stops with "The Data Protection API is not enabled". The script
  runs `tfsconfig` as SYSTEM from a scheduled task.
- **Port 22:** Azure DevOps' own ssh service would take Windows' sshd port, so
  it is off; git goes over HTTP.
- **New administrators:** a user added to Windows' Administrators gets 401 from
  Azure DevOps until the next identity sync. The script adds `ADMIN_USER` to
  the administrator groups with `TFSSecurity`.
- **The ch provider has no `onctl restart`:** after resizing the disk, start the
  VM again by hand with the same `cloud-hypervisor` settings, or create it from
  an image that is already 80 GB.

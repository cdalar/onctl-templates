# Azure DevOps Server

Installs Azure DevOps Server on a Windows Server VM: a basic single server with
SQL Server Express, IIS on port 80 and a `DefaultCollection`. Azure DevOps
Server runs only on Windows, and `onctl -a` runs shell scripts on Linux, so
`install.sh` runs on your machine and drives the VM over ssh with PowerShell.

Tried on aimax (2026-12-12): Windows Server 2025 on the `ch` provider, Azure
DevOps Server 20.0.37104.1. Install and configuration took about 20 minutes.

## Why there is no `-a`

`onctl create -a <template>` copies a bash script to the VM and runs it there.
That can't work on Windows, so this template is `type: local`: create the VM
without `-a`, then run `install.sh` yourself.

## Before you start

- **A Linux KVM host** with `cloud-hypervisor`, `dnsmasq`, `qemu-img` and
  `genisoimage` (or `mkisofs`, `xorriso`), 12 GB of free memory and up to 80 GB of
  disk. Run everything below on it, as root.
- **The UEFI firmware**, `CLOUDHV.fd`, and **a Windows Server 2025 image** with
  the virtio drivers, cloudbase-init and OpenSSH Server. No image is published:
  build one with onctl's
  [TESTING-ch-windows.md](https://github.com/cdalar/onctl/blob/main/TESTING-ch-windows.md),
  which also says where to get the firmware.
- **An ssh key**, here `~/.ssh/id_ed25519`.

## Run it

**1. Get this template:**

```sh
git clone https://github.com/cdalar/onctl-templates
cd onctl-templates/azure-devops-server
```

**2. Make an 80 GB copy of the Windows image.** The usual 40 GB is too small:

```sh
cd ~/.onctl/cloud-hypervisor/images
cp --sparse=always windows.raw windows-80g.raw
qemu-img resize -f raw windows-80g.raw 80G
cd -
```

**3. Set the `ch` section of `~/.onctl/onctl.yaml`:**

```yaml
ch:
  os: windows
  kernelImage: ~/.onctl/cloud-hypervisor/images/CLOUDHV.fd
  rootfsImage: ~/.onctl/cloud-hypervisor/images/windows-80g.raw
  vcpuCount: 4
  memSizeMib: 12288
  network:
    bridge: chbr1
    cidr: 172.20.0.1/24
  vm:
    username: Administrator
```

**4. Create the VM,** and take its address from the list:

```sh
onctl -p ch create -n ado-server -k ~/.ssh/id_ed25519.pub
onctl -p ch ls
export VM_IP=172.20.0.2
```

**5. Remove the Recovery partition,** if the image has one. It sits right after
C: and stops C: from growing into the new space:

```sh
ssh -i ~/.ssh/id_ed25519 Administrator@$VM_IP \
  'powershell -NoProfile -Command "reagentc /disable; Get-Partition -DiskNumber 0 | Where-Object Type -eq Recovery | Remove-Partition -Confirm:$false"'
```

**6. Install Azure DevOps Server.** The script grows C: first:

```sh
read -rs ADMIN_PASSWORD && export ADMIN_PASSWORD   # for the web login; it isn't shown
./install.sh
```

Then open `http://VM_IP/DefaultCollection` and sign in as `adoadmin` with that
password. Create a project and a personal access token there. The other settings
are in [template.yaml](template.yaml).

In the 2026-12-12 run the disk was resized after creating the VM. Resizing the
image first, as above, saves a manual restart but hasn't been run end to end yet.

## Good to know

- **It is a trial.** The script starts Azure DevOps Server's trial. Enter a
  license to keep using it.
- **HTTP only.** For HTTPS, add a certificate and a binding in IIS and change the
  server's public URL yourself.
- **Back it up** by copying the VM's `disk.raw` while the VM is off. The script
  makes an empty server: it doesn't bring back repositories or tokens.
- **Keep the images private.** A disk holds passwords and tokens, and Windows and
  Azure DevOps Server are under Microsoft's licenses.

## Air-gapped

Download beforehand and upload with the script:

- `ADO_ISO`: the Azure DevOps Server ISO
- `SQLEXPRESS_EXE`: `SQLEXPR_x64_ENU.exe` (configuration otherwise downloads it)

## Things that bit

- **Disk:** C: needs about 25 GB free, or the script stops.
- **DPAPI:** over a key-based ssh login Windows has no DPAPI master key, and
  `tfsconfig` stops with "The Data Protection API is not enabled". The script
  runs `tfsconfig` as SYSTEM from a scheduled task.
- **Port 22:** Azure DevOps' own ssh service would take Windows' sshd port, so
  it is off; git goes over HTTP.
- **New administrators:** a user added to Windows' Administrators gets 401 from
  Azure DevOps until the next identity sync. The script adds `ADMIN_USER` to
  the administrator groups with `TFSSecurity`.
- **The ch provider has no `onctl restart`:** if you resize a VM's disk after
  creating it, start the VM again by hand with the same `cloud-hypervisor`
  settings.

# SPDX-FileCopyrightText: Copyright (c) 2026 NVIDIA CORPORATION & AFFILIATES. All rights reserved.
# SPDX-License-Identifier: Apache-2.0

define UBUNTU_CLOUD_INIT_USER_DATA_TEMPLATE
$(CLOUD_INIT_USER_DATA_TEMPLATE)
- snap wait system seed.loaded
- test "$$(. /etc/os-release; printf '%s' "$$VERSION_ID")" != 22.04 || apt-get install -y linux-generic-hwe-22.04
packages:
- snapd
endef

define DEBIAN_CLOUD_INIT_USER_DATA_TEMPLATE
$(CLOUD_INIT_USER_DATA_TEMPLATE)
- snap install snapd
- snap wait system seed.loaded
packages:
- snapd
endef

define DEBIAN_13@aa_CLOUD_INIT_USER_DATA_TEMPLATE
$(CLOUD_INIT_USER_DATA_TEMPLATE)
- systemctl enable --now apparmor.service
- snap install snapd
- snap wait system seed.loaded
packages:
- apparmor
- snapd
endef

$(eval $(call define-instance,debian-cloud-13.$(GARDEN_ARCH),aa))

define FEDORA_CLOUD_INIT_USER_DATA_TEMPLATE
$(CLOUD_INIT_USER_DATA_TEMPLATE)
- test -e /snap || test -L /snap || ln -s /var/lib/snapd/snap /snap
- snap wait system seed.loaded
packages:
- snapd
endef

define ARCHLINUX_CLOUD_INIT_USER_DATA_TEMPLATE
$(CLOUD_INIT_USER_DATA_TEMPLATE)
- pacman -Syu --noconfirm --needed base-devel git
- |
  su - archlinux -c '
      set -eu
      git clone https://aur.archlinux.org/snapd.git
      cd snapd
      makepkg --syncdeps --install --noconfirm
  '
- test -e /snap || test -L /snap || ln -s /var/lib/snapd/snap /snap
- systemctl enable --now snapd.socket
- snap wait system seed.loaded
endef

define ARCHLINUX@aa_CLOUD_INIT_USER_DATA_TEMPLATE
$(CLOUD_INIT_USER_DATA_TEMPLATE)
- sed -i -e 's/GRUB_CMDLINE_LINUX_DEFAULT="\(.*\)"/GRUB_CMDLINE_LINUX_DEFAULT="\1 lsm=landlock,lockdown,yama,integrity,apparmor,bpf"/' /etc/default/grub
- grub-mkconfig -o /boot/grub/grub.cfg
- systemctl enable --now apparmor.service
- pacman -Syu --noconfirm --needed base-devel git
- |
  su - archlinux -c '
      set -eu
      git clone https://aur.archlinux.org/snapd.git
      cd snapd
      makepkg --syncdeps --install --noconfirm
  '
- test -e /snap || test -L /snap || ln -s /var/lib/snapd/snap /snap
- systemctl enable --now snapd.socket
- snap wait system seed.loaded
packages:
- apparmor
endef

$(eval $(call define-instance,archlinux-cloud.$(GARDEN_ARCH),aa))

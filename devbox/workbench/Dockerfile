# devbox workbench — one shared container for every Node-only project in $DEVBOX_HOME/Projects.
#
# Projects with their own system stack (portal: PHP, MariaDB, …) keep their own
# .devcontainer; everything that is "just Node" shares this image, so a laptop maintains one
# toolchain instead of one container per repo. See devbox/README.md.
FROM ubuntu:24.04

ARG USERNAME=dev
ARG USER_UID=1000
ARG USER_GID=1000
ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    TZ=America/Toronto

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      bash-completion build-essential ca-certificates curl fd-find git gnupg jq less \
      locales openssh-client procps python3 ripgrep rsync sudo tzdata unzip vim-tiny \
      xz-utils zsh \
 && rm -rf /var/lib/apt/lists/*

# ubuntu:24.04 ships a uid-1000 "ubuntu" user. Replace it so files written into the bind
# mounts get the uid the rest of the devbox containers use.
RUN (userdel -r ubuntu 2>/dev/null || true) \
 && groupadd --gid "${USER_GID}" "${USERNAME}" \
 && useradd --uid "${USER_UID}" --gid "${USER_GID}" --create-home --shell /usr/bin/zsh "${USERNAME}" \
 && echo "${USERNAME} ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/${USERNAME}" \
 && chmod 0440 "/etc/sudoers.d/${USERNAME}"

USER ${USERNAME}
WORKDIR /home/${USERNAME}

# Pre-create every path compose mounts a NAMED volume on: Docker seeds a new named volume
# from the image directory, ownership included. Without these, the volumes come up
# root-owned and mise/zinit cannot write their own data.
RUN mkdir -p .local/bin .local/share/mise .local/share/zinit .local/state .cache .config Projects

RUN curl -fsSL https://mise.run | sh \
 && curl -fsSL https://claude.ai/install.sh | bash

ENV PATH="/home/${USERNAME}/.local/bin:/home/${USERNAME}/.local/share/mise/shims:${PATH}"

WORKDIR /home/${USERNAME}/Projects
CMD ["sleep", "infinity"]

# Workspace

Follow the current project instructions. Keep credentials and private network settings outside version control.

This is an isolated Linux environment on Windows. The rules below are deliberate, so do not try to work around them.

- Network: there is only a loopback interface. Everything leaves through the HTTP proxy at `http://127.0.0.1:3128`, which is already set for the shell, git, SSH, npm, Maven, Gradle and Node `fetch`. A program that ignores the proxy fails with "Network is unreachable": give it this proxy. UDP and ping do not work.
- "Connection reset" or refused proxy connections usually mean that the exit guard closed the network. `/usr/local/bin/claude-egress-line` shows the reason. Ask the user to open Claude-WSL on Windows. Do not change the proxy settings.
- `sudo` does not work ("no new privileges"). For system packages, ask the user to run `.\Claude-WSL maintenance` on Windows and then `apt-get install NAME`. Compilers and pip come with the optional component `devtools`. For Python packages, prefer a virtual environment.
- A development server is not visible from Windows. Ask the user to run `.\Claude-WSL forward PORT` on Windows, then open `http://localhost:PORT` there.
- Windows drives are not mounted. Files arrive in `~/Downloads/Imports` or `~/projects` when the user imports them.

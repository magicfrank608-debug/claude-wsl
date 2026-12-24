#!/usr/bin/python3
import configparser
from pathlib import Path
import shutil

home=Path.home()
canonical=home/'.config/fcitx5'
trial=home/'.config/claude-trial-desktop/fcitx5'
canonical.mkdir(mode=0o700,parents=True,exist_ok=True)
profile=canonical/'profile'
if 'Name=pinyin' not in profile.read_text():
    raise SystemExit('Canonical pinyin profile is missing; configuration not changed')
config=canonical/'config'
parser=configparser.ConfigParser(interpolation=None)
parser.optionxform=str
parser.read(config)
section='Hotkey/TriggerKeys'
if not parser.has_section(section): parser.add_section(section)
values=dict(parser.items(section))
if 'Control+space' not in values.values():
    parser.set(section,str(max([-1]+[int(k) for k in values if k.isdigit()])+1),'Control+space')
values=dict(parser.items(section))
if 'Control+Shift+space' not in values.values():
    parser.set(section,str(max([-1]+[int(k) for k in values if k.isdigit()])+1),'Control+Shift+space')
with config.open('w') as output: parser.write(output,space_around_delimiters=False)
# A daemon from the earlier launcher may still have this configuration path.
# Give it the same pinyin profile until it is restarted with the corrected path.
trial.mkdir(mode=0o700,parents=True,exist_ok=True)
for name in ('config','profile'):
    shutil.copyfile(canonical/name,trial/name)
    (trial/name).chmod(0o600)
print('Pinyin enabled in canonical and existing desktop configuration; both switch shortcuts configured.')

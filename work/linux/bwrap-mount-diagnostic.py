#!/usr/bin/python3
import os, sys, json
args=sys.argv[1:]
paths=[]
i=0
while i<len(args):
    a=args[i]
    if a in ('--bind','--ro-bind','--dev-bind','--bind-try','--ro-bind-try','--dev-bind-try') and i+2<len(args):
        paths.append([a,args[i+1],args[i+2]])
        i+=3
    elif a in ('--tmpfs','--dir','--remount-ro','--proc','--dev','--symlink') and i+1<len(args):
        paths.append([a,args[i+1]])
        i+=2
    else:
        i+=1
print('BWRAP_MOUNTS='+json.dumps(paths),file=sys.stderr,flush=True)
os.execv('/usr/bin/bwrap',['bwrap',*args])
import fcntl
import json
import os
from pathlib import Path
import pty
import re
import select
import signal
import struct
import subprocess
import tempfile
import termios
import time

pkg = Path(__file__).resolve().parents[1]
agent = Path.home() / '.pi' / 'agent'
temporary = tempfile.TemporaryDirectory(prefix='pi-compact-tools-')
launch_log = Path(temporary.name)/'launched.jsonl'
launch_log.write_text('')
preload = Path(temporary.name)/'mock-editor.mjs'
preload.write_text(r'''
import childProcess from 'node:child_process';
import {EventEmitter} from 'node:events';
import {appendFileSync} from 'node:fs';
import {syncBuiltinESMExports} from 'node:module';
const original=childProcess.spawn;
childProcess.spawn=(...parameters)=>{
  const [command,args,options]=parameters;
  if(command!=='/usr/bin/ghostty')return original(...parameters);
  appendFileSync(new URL('./launched.jsonl',import.meta.url),JSON.stringify({command,args,options})+'\n');
  const child=new EventEmitter();
  child.unref=()=>{};
  queueMicrotask(()=>child.emit('spawn'));
  return child;
};
syncBuiltinESMExports();
''')
generator = r'''
import {readFileSync,writeFileSync} from 'node:fs';
import {pathToFileURL} from 'node:url';
const version=readFileSync('install/current-version','utf8').trim();
const root=new URL(`./install/releases/${version}/node_modules/@earendil-works/`,pathToFileURL(process.cwd()+'/'));
const {SessionManager,initTheme}=await import(new URL('pi-coding-agent/dist/index.js',root));
const {backgroundAnsi,foregroundAnsi,parseColor}=await import(new URL('pi-tui/dist/index.js',root));
initTheme('dark',false);
const session=SessionManager.create(process.argv[1],process.argv[1]);
const pythonPath=process.argv[1]+'/worker.py';
const typescriptPath=process.argv[1]+'/config.ts';
writeFileSync(pythonPath,"def run(process):\n    process.send_signal(2)\n    return 'SMOKE_EDIT_PY'\n");
writeFileSync(typescriptPath,'const content = readFile("new.json");\n// SMOKE_EDIT_TS\n');
const timestamp=Date.now();
const assistant=content=>({role:'assistant',content,api:'openai-responses',provider:'openai',model:'gpt-4.1',usage:{input:0,output:0,cacheRead:0,cacheWrite:0,totalTokens:0,cost:{input:0,output:0,cacheRead:0,cacheWrite:0,total:0}},stopReason:'stop',timestamp});
const tools=[
 {id:'read',name:'read',arguments:{path:'/tmp/settings.json'},output:'SMOKE_READ_HIDDEN'},
 {id:'middle',name:'bash',arguments:{command:'middle-command'},output:'SMOKE_MIDDLE_HIDDEN'},
 {id:'python',name:'edit',arguments:{path:'worker.py',edits:[{oldText:'send_signal(1)',newText:'send_signal(2)'}]},output:'Edited',details:{diff:" 1 def run(process):\n-2     process.send_signal(1)\n+2     process.send_signal(2)\n 3     return 'SMOKE_EDIT_PY'",firstChangedLine:2}},
 {id:'typescript',name:'edit',arguments:{path:'config.ts',edits:[{oldText:'old.json',newText:'new.json'}]},output:'Edited',details:{diff:'-1 const content = readFile("old.json");\n+1 const content = readFile("new.json");\n 2 // SMOKE_EDIT_TS',firstChangedLine:1}},
];
tools.push({id:'bash',name:'bash',arguments:{command:'first-command\nsecond-command\nSMOKE_CMD_HIDDEN',description:'Run smoke command'},output:'SMOKE_BASH_HIDDEN\nline-1\nline-2\nline-3\nSMOKE_BASH_TAIL'});
session.appendMessage({role:'user',content:'First turn',timestamp});
session.appendMessage(assistant([{type:'text',text:'First response'}]));
session.appendMessage({role:'user',content:'Renderer smoke test; no tools are executed.\nSecond prompt line.',timestamp});
session.appendMessage({...assistant(tools.map(({id,name,arguments:args})=>({type:'toolCall',id,name,arguments:args}))),stopReason:'toolUse'});
for(const tool of tools)session.appendMessage({role:'toolResult',toolCallId:tool.id,toolName:tool.name,content:[{type:'text',text:tool.output}],details:tool.details,isError:false,durationMs:450,timestamp});
session.appendMessage(assistant([{type:'text',text:'SMOKE_READY'}]));
console.log(JSON.stringify({session:session.getSessionFile(),pythonPath,typescriptPath,functionAnsi:foregroundAnsi(parseColor('#FFE57F'),'truecolor'),removedBg:backgroundAnsi(parseColor('#3C0000'),'truecolor'),addedBg:backgroundAnsi(parseColor('#041E49'),'truecolor')}));
'''
metadata = json.loads(subprocess.run(['node','--input-type=module','-e',generator,temporary.name],cwd=agent,check=True,capture_output=True,text=True).stdout)
rows, cols = 60,160
master, slave = pty.openpty()
fcntl.ioctl(slave,termios.TIOCSWINSZ,struct.pack('HHHH',rows,cols,0,0))
command = [str(agent/'bin/pi'),'--session',metadata['session'],'--no-extensions','-e',str(pkg/'extensions/compact-tools.js'),'-e',str(pkg/'extensions/tui-chrome.js'),'--use-theme','dark']
process = subprocess.Popen(command,stdin=slave,stdout=slave,stderr=slave,cwd=temporary.name,env={**os.environ,'TERM':'xterm-ghostty','TERM_PROGRAM':'ghostty','NODE_OPTIONS':f'--import={preload.as_uri()}'})
os.close(slave)
data = b''

def screen():
    text = data.decode('utf-8','replace')
    grid = [[' ']*cols for _ in range(rows)]
    y = x = i = 0
    while i<len(text):
        char = text[i]
        if char=='\x1b':
            if text[i:i+2]=='\x1b]':
                match = re.search(r'\x07|\x1b\\',text[i+2:])
                if not match: break
                i += 2+match.end()
                continue
            match = re.match(r'\x1b\[([0-?]*)([ -/]*)([@-~])',text[i:])
            if match:
                raw,_,code = match.groups()
                values = [int(value) if value.isdigit() else 0 for value in raw.lstrip('?<>').split(';')]
                amount = values[0] or 1
                if code in ('H','f'):
                    y = min(rows-1,amount-1)
                    x = min(cols-1,(values[1] or 1)-1) if len(values)>1 else 0
                elif code=='A': y=max(0,y-amount)
                elif code=='B': y=min(rows-1,y+amount)
                elif code=='C': x=min(cols-1,x+amount)
                elif code=='D': x=max(0,x-amount)
                elif code=='G': x=min(cols-1,amount-1)
                elif code=='d': y=min(rows-1,amount-1)
                elif code=='J':
                    if values[0] in (2,3): grid=[[' ']*cols for _ in range(rows)]
                    elif values[0]==0:
                        grid[y][x:]=[' ']*(cols-x)
                        for row in range(y+1,rows): grid[row]=[' ']*cols
                elif code=='K':
                    if values[0]==2: grid[y]=[' ']*cols
                    elif values[0]==0: grid[y][x:]=[' ']*(cols-x)
                    elif values[0]==1: grid[y][:x+1]=[' ']*(x+1)
                elif code=='X': grid[y][x:min(cols,x+amount)]=[' ']*min(amount,cols-x)
                i += match.end()
                continue
            i += 2
            continue
        if char=='\r': x=0
        elif char=='\n': y=min(rows-1,y+1)
        elif char>=' ' and char!='\x7f':
            grid[y][x]=char
            x=min(cols-1,x+1)
        i += 1
    return [''.join(row).rstrip() for row in grid]

def wait_for(check,seconds=10):
    global data
    until=time.monotonic()+seconds
    while time.monotonic()<until:
        ready,_,_=select.select([master],[],[],0.1)
        if ready:
            try: data+=os.read(master,65536)
            except OSError: break
        lines=screen()
        if check(lines): return lines
        if process.poll() is not None: break
    raise AssertionError('\n'.join(screen()))

def has(lines,marker):
    return any(marker in line for line in lines)

def launches():
    return [json.loads(line) for line in launch_log.read_text().splitlines()]

def open_edit(lines,filename):
    y=next(i for i,line in enumerate(lines) if filename in line and '↗ Open' in line)
    x=lines[y].index('↗ Open')+2
    os.write(master,f'\x1b[<35;{x+1};{y+1}M\x1b[<0;{x+1};{y+1}M\x1b[<0;{x+1};{y+1}m'.encode())

def framed(lines):
    return any(line.lstrip().startswith('\u256d') for line in lines)

try:
    lines=wait_for(lambda lines:has(lines,'SMOKE_READY') and has(lines,'SMOKE_EDIT_PY') and has(lines,'SMOKE_EDIT_TS'))
    assert sum('Before' in line and 'After' in line for line in lines)==2
    assert any(line.startswith('❯ ') and 'First turn' in line for line in lines)
    assert any(line.startswith('Pi ') and 'First response' in line for line in lines)
    second = next(i for i,line in enumerate(lines) if line.startswith('❯ ') and 'Renderer smoke test' in line)
    assert lines[second-1] == '─'*cols
    assert lines[second+1].startswith('  ') and 'Second prompt line.' in lines[second+1]
    assert any(line.startswith('┌▸ ✓ Read') for line in lines)
    assert any(line.startswith('├▸ ✓ Bash middle-command') for line in lines)
    assert any(line.startswith('└▾ ✓ Bash Run smoke command') for line in lines)
    assert not has(lines,'SMOKE_MIDDLE_HIDDEN')
    assert not has(lines,'SMOKE_READ_HIDDEN') and not has(lines,'SMOKE_BASH_HIDDEN')
    assert has(lines,'SMOKE_BASH_TAIL')
    for color in ['removedBg','addedBg']:
        assert metadata[color].encode() in data, f'missing {color} in split diff'
    for name in ['send_signal','readFile']:
        assert metadata['functionAnsi'].encode()+name.encode() in data, f'{name} lacks the Shiki function color'
    hovered=len(data)
    open_edit(lines,'worker.py')
    lines=wait_for(lambda lines:has(lines,'Opening in Nvim') and len(launches())==1)
    assert b'\x1b]22;pointer\x1b\\' in data[hovered:], 'Open must use the shared hover pointer'
    assert launches()[0]['args']==[f'--working-directory={temporary.name}','-e','/usr/bin/nvim','-c','2','--',metadata['pythonPath']]
    assert launches()[0]['options']=={'cwd':temporary.name,'detached':True,'stdio':'ignore','shell':False}
    Path(metadata['typescriptPath']).unlink()
    open_edit(lines,'config.ts')
    wait_for(lambda lines:has(lines,'File no longer exists'))
    assert len(launches())==1, 'missing file must not launch a terminal'
    Path(metadata['typescriptPath']).write_text('const content = readFile("new.json");\n// SMOKE_EDIT_TS\n')
    os.write(master,b'SMOKE_TYPED')
    lines=wait_for(lambda lines:has(lines,'SMOKE_TYPED'))
    y=next(i for i,line in enumerate(lines) if 'SMOKE_TYPED' in line)
    assert lines[y].startswith('❯ ') and not framed(lines), 'typing must reach the prompt-style composer'
    assert '─'*20 not in lines[y-1] and not lines[y+1], 'composer must have a blank row above the footer instead of a border'
    x=lines[y].index('SMOKE_TYPED')+6
    os.write(master,f'\x1b[<0;{x+1};{y+1}M\x1b[<0;{x+1};{y+1}m'.encode())
    os.write(master,b'X')
    wait_for(lambda lines:has(lines,'SMOKE_XTYPED'))
    os.write(master,b'\x03')
    wait_for(lambda lines:not has(lines,'SMOKE_XTYPED'))
    os.write(master,b'/')
    wait_for(lambda lines:framed(lines) and has(lines,'Open settings menu'))
    os.write(master,b'\x1b')
    wait_for(lambda lines:not framed(lines))
    os.write(master,b'\x7f')
    os.write(master,b'/settings\r')
    wait_for(framed)
    os.write(master,b'\x1b')
    wait_for(lambda lines:not framed(lines))
    os.write(master,b'\x0f')
    wait_for(lambda lines:has(lines,'SMOKE_READ_HIDDEN') and has(lines,'SMOKE_BASH_HIDDEN') and has(lines,'SMOKE_EDIT_PY'))
    os.write(master,b'\x0f')
    lines=wait_for(lambda lines:not has(lines,'SMOKE_READ_HIDDEN') and not has(lines,'SMOKE_BASH_HIDDEN') and has(lines,'SMOKE_EDIT_TS'))
    y=next(i for i,line in enumerate(lines) if 'Run smoke command' in line)
    os.write(master,f'\x1b[<0;8;{y+1}M\x1b[<0;8;{y+1}m'.encode())
    lines=wait_for(lambda lines:has(lines,'SMOKE_BASH_HIDDEN'))
    y=next(i for i,line in enumerate(lines) if 'Run smoke command' in line)
    os.write(master,f'\x1b[<0;20;{y+1}M\x1b[<0;20;{y+1}m'.encode())
    wait_for(lambda lines:not has(lines,'SMOKE_BASH_HIDDEN'))
    resized=len(data)
    cols=90
    fcntl.ioctl(master,termios.TIOCSWINSZ,struct.pack('HHHH',rows,cols,0,0))
    process.send_signal(signal.SIGWINCH)
    wait_for(lambda lines:not has(lines,'Before') and has(lines,'process.send_signal(1)') and has(lines,'process.send_signal(2)'))
    for color in ['removedBg','addedBg']:
        assert metadata[color].encode() in data[resized:], f'missing {color} in unified diff'
    reloaded=len(data)
    os.write(master,b'/reload\r')
    wait_for(lambda lines:has(lines,'Reloaded keybindings') and has(lines,'SMOKE_EDIT_PY') and has(lines,'SMOKE_EDIT_TS'))
    assert metadata['functionAnsi'].encode()+b'send_signal' in data[reloaded:], 'reloaded history lacks Shiki colors'
    for color in ['removedBg','addedBg']:
        assert metadata[color].encode() in data[reloaded:], f'reloaded history lacks {color}'
    cols=160
    fcntl.ioctl(master,termios.TIOCSWINSZ,struct.pack('HHHH',rows,cols,0,0))
    process.send_signal(signal.SIGWINCH)
    lines=wait_for(lambda lines:sum('Before' in line and 'After' in line for line in lines)==2 and has(lines,'SMOKE_EDIT_TS'))
    open_edit(lines,'config.ts')
    wait_for(lambda lines:len(launches())==2 and has(lines,'Opening in Nvim'))
    assert launches()[1]['args'][-4:]==['-c','1','--',metadata['typescriptPath']]
    os.write(master,b'\x1b[200~PASTE_HEAD'+b'z'*700+b'PASTE_TAIL\x1b[201~')
    lines=wait_for(lambda lines:has(lines,'PASTE_TAIL'))
    y=next(i for i,line in enumerate(lines) if 'PASTE_TAIL' in line)
    assert lines[y-1].startswith('↑ ') and temporary.name in lines[y+1], 'two prompt rows must reach the footer without a gap'
    assert not has(lines,'PASTE_HEAD') and sum('z'*20 in line for line in lines)==2
    x=lines[y].index('PASTE_TAIL')
    os.write(master,f'\x1b[<0;{x+1};{y+1}M\x1b[<0;{x+1};{y+1}m'.encode())
    os.write(master,b'X')
    wait_for(lambda lines:has(lines,'XPASTE_TAIL'))
    os.write(master,b'\x03')
    wait_for(lambda lines:not has(lines,'z'*20) and '❯' in lines)
    os.write(master,b'\x04')
    assert process.wait(timeout=5)==0
    print('Native TUI passed: single unframed editor, floating autocomplete and selector, Shiki Python/TS function colors, red/blue change backgrounds, Open button click/missing file/reload (mocked launcher), split/unified resize, persistent edit diffs, shell preview/click, Ctrl+O, reload and shutdown; no model requests or tool execution.')
finally:
    if process.poll() is None:
        process.terminate()
        try: process.wait(timeout=3)
        except subprocess.TimeoutExpired: process.kill(); process.wait()
    os.close(master)
    temporary.cleanup()

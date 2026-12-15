import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile

agent = Path(__file__).resolve().parents[1]
generator = r'''
import {EventEmitter} from 'node:events';
import {stat} from 'node:fs/promises';
import {createNvimOpener,resolveEditTarget} from './lib/editor-open.js';
let launch;
const feedback=[];
const opener=createNvimOpener({
  stat,
  spawn(command,args,options){
    launch={command,args,options};
    const child=new EventEmitter();
    child.unref=()=>{};
    queueMicrotask(()=>child.emit('spawn'));
    return child;
  },
  feedback:(text)=>feedback.push(text),
});
const opened=await opener.open(resolveEditTarget(process.argv[1],process.argv[2],57));
opener.dispose();
if(!opened)throw new Error(feedback.join('\n'));
console.log(JSON.stringify(launch));
'''

print('Testing real Ghostty/Nvim; the test window closes automatically.')
with tempfile.TemporaryDirectory(prefix='pi-editor-open-') as directory:
    root = Path(directory)
    source = root/"target ' quoted.js"
    result = root/'cursor.json'
    source.write_text(''.join(f'const line{i} = {i};\n' for i in range(1, 101)))
    metadata = json.loads(subprocess.run(
        ['node', '--input-type=module', '-e', generator, str(source), directory],
        cwd=agent, check=True, capture_output=True, text=True,
    ).stdout)
    probe = 'lua vim.defer_fn(function() vim.fn.writefile({vim.json.encode({line=vim.fn.line("."),file=vim.fn.expand("%:p"),argv=vim.v.argv})},' + json.dumps(str(result)) + '); vim.cmd("qa!") end, 900)'
    args = metadata['args'][:-2] + ['-i', 'NONE', '-c', probe] + metadata['args'][-2:]
    process = subprocess.Popen(
        [metadata['command'], '--wait-after-command=false', *args],
        cwd=metadata['options']['cwd'], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        start_new_session=True,
        env={**os.environ, 'XDG_STATE_HOME': str(root/'state'), 'NVIM_LOG_FILE': str(root/'nvim.log')},
    )
    try:
        _, stderr = process.communicate(timeout=12)
        assert process.returncode == 0, stderr.decode('utf8', 'replace')
        actual = json.loads(result.read_text())
        assert actual['file'] == str(source), actual
        assert actual['line'] == 57, actual
        assert actual['argv'][actual['argv'].index('-c') + 1] == '57', actual
        print('Real Ghostty → configured Nvim passed: original launcher argv, quoted path and cursor at line 57.')
    finally:
        if process.poll() is None:
            os.killpg(process.pid, signal.SIGTERM)
            process.wait(timeout=3)

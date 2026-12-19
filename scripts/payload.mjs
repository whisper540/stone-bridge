import { createHash } from 'node:crypto'
import { execFileSync as run } from 'node:child_process'
import { mkdirSync,readFileSync,copyFileSync,existsSync } from 'node:fs'
import { resolve } from 'node:path'
const dest=resolve('src-tauri/payload')
mkdirSync(dest,{recursive:true})
if(process.platform==='win32'){
  const zip=resolve('src-tauri/payload-cache.zip')
  if(!existsSync(zip))run('curl.exe',['-fLsS','--retry','3','https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.4.0.0p1-Preview/OpenSSH-Win64.zip','-o',zip])
  if(createHash('sha256').update(readFileSync(zip)).digest('hex')!=='b67ff8becd203502190ec42ac7787c24c2cd3325ed7700485fe7a1c83d2a7957') throw Error('OpenSSH checksum mismatch')
  run('tar.exe',['-xf',zip,'-C',dest,'--strip-components','1'])
}else if(process.platform==='darwin'){
  run('bash',['scripts/mac-payload.sh',dest],{stdio:'inherit'})
}else throw Error('Build on Windows or macOS')

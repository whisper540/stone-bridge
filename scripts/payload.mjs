import { createHash } from 'node:crypto'
import { execFileSync as run } from 'node:child_process'
import { mkdirSync,readFileSync,copyFileSync,existsSync,mkdtempSync,rmSync } from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
const dest=resolve('src-tauri/payload')
const [mode,...args]=process.argv.slice(2)
const env={...process.env}
const build=()=>{
  const require=createRequire(import.meta.url)
  run(process.execPath,[require.resolve('@tauri-apps/cli/tauri.js'),'build',...args],{env,stdio:'inherit'})
}
mkdirSync(dest,{recursive:true})
if(process.platform==='win32'){
  const zip=resolve('src-tauri/payload-cache.zip')
  if(!existsSync(zip))run('curl.exe',['-fLsS','--retry','3','https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.4.0.0p1-Preview/OpenSSH-Win64.zip','-o',zip])
  if(createHash('sha256').update(readFileSync(zip)).digest('hex')!=='b67ff8becd203502190ec42ac7787c24c2cd3325ed7700485fe7a1c83d2a7957') throw Error('OpenSSH checksum mismatch')
  run('tar.exe',['-xf',zip,'-C',dest,'--strip-components','1'])
  if(mode==='--build')build()
}else if(process.platform==='darwin'){
  const work=mkdtempSync(join(tmpdir(),'stone-bridge-openssl-'))
  try {
    const config=JSON.parse(readFileSync('src-tauri/tauri.conf.json','utf8'))
    env.MACOSX_DEPLOYMENT_TARGET=config.bundle.macOS.minimumSystemVersion
    env.OPENSSL_DIR=join(work,'install')
    env.OPENSSL_LIB_DIR=join(env.OPENSSL_DIR,'lib')
    env.OPENSSL_INCLUDE_DIR=join(env.OPENSSL_DIR,'include')
    env.OPENSSL_STATIC='1'
    run('bash',['scripts/mac-openssl.sh',work],{env,stdio:'inherit'})
    run('bash',['scripts/mac-payload.sh',dest],{env,stdio:'inherit'})
    copyFileSync(join(work,'openssl-LICENSE.txt'),join(dest,'openssl-LICENSE.txt'))
    if(mode==='--build')build()
  } finally {
    rmSync(work,{recursive:true,force:true})
  }
}else throw Error('Build on Windows or macOS')

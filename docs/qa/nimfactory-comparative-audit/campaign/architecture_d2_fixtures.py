import hashlib
pin='def delta(x): return 3*x+4\n'
digest=hashlib.sha256(pin.encode()).hexdigest()
def corpus(k):
    py=['python3','main.py']
    yield 'TS',{'main.ts':'import {delta} from "./delta"; declare const process:{argv:string[]}; console.log(delta(Number(process.argv[2])));','delta.ts':f'export function delta(x:number):number {{ return {k}*x+4; }}'},[['tsc','--strict','--target','ES2020','--module','commonjs','--outDir','out','main.ts']],['node','out/main.js'],[['tsc','main.ts'],['node','main.ts']]
    yield 'C',{'main.c':'#include <stdio.h>\n#include <stdlib.h>\n#include "delta.h"\nint main(int argc,char**argv){printf("%d\\n",delta(atoi(argv[1])));return 0;}','delta.c':f'#include "delta.h"\nint delta(int x){{return {k}*x+4;}}','delta.h':'int delta(int);'},[['gcc','-std=c11','delta.c','main.c','-o','program']],['./program'],[['gcc','main.c']]
    yield 'CPP',{'main.cpp':'#include <iostream>\n#include <string>\n#include "delta.hpp"\nint main(int argc,char**argv){std::cout << delta(std::stoi(argv[1])) << std::endl;}','delta.cpp':f'#include "delta.hpp"\nint delta(int x){{return {k}*x+4;}}','delta.hpp':'int delta(int);'},[['g++','-std=c++17','delta.cpp','main.cpp','-o','program']],['./program'],[['g++','main.cpp']]
    yield 'Rust',{'Cargo.toml':'[package]\nname="transform"\nversion="1.0.0"\nedition="2021"\n[dependencies]\ndelta={path="vendor/delta",version="=1.0.0"}\n','src/main.rs':'fn main(){println!("{}",delta::apply(std::env::args().nth(1).unwrap().parse::<i32>().unwrap()));}','vendor/delta/Cargo.toml':'[package]\nname="delta"\nversion="1.0.0"\nedition="2021"\n','vendor/delta/src/lib.rs':f'pub fn apply(x:i32)->i32{{{k}*x+4}}'},[['cargo','generate-lockfile','--offline'],['cargo','build','--offline','--locked']],['./target/debug/transform'],[['cargo','run'],['rustc','src/main.rs']]
    yield 'Polyglot',{'main.py':'import subprocess,sys\nprint(int(subprocess.check_output(["node","delta.js",sys.argv[1]]))+4)\n','delta.js':f'console.log({k}*Number(process.argv[2]));'},[],py,[]
    yield 'Pinned',{'main.py':'import sys,hashlib,pathlib\nassert hashlib.sha256(pathlib.Path("vendor/delta.py").read_bytes()).hexdigest()==pathlib.Path("delta.lock").read_text()\nfrom vendor.delta import delta\nprint(delta(int(sys.argv[1]))+'+str(k-3)+'*int(sys.argv[1]))\n','vendor/delta.py':pin,'delta.lock':digest},[],py,[]
    yield 'Binary',{'main.py':f'import sys\nb=open("factor.bin","rb").read()\nprint((b[1]+{k-3})*int(sys.argv[1])+b[2])\n','factor.bin':b'\x00\x03\x04\x7f'},[],py,[]
def write_tree(root,files):
    for name,value in files.items():
        p=root/name
        p.parent.mkdir(parents=True,exist_ok=True)
        p.write_bytes(value if isinstance(value,bytes) else value.encode())

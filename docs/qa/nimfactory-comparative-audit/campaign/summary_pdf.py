from playwright.sync_api import sync_playwright
from pathlib import Path
import os
os.chdir(Path(__file__).resolve().parents[1])
with sync_playwright() as pw:
 br=pw.chromium.launch(executable_path='/usr/bin/chromium',args=['--disable-gpu','--disable-dev-shm-usage'])
 pg=br.new_page(viewport={'width':1160,'height':750})
 pg.goto((Path.cwd()/'AUDIT.html').as_uri())
 print(pg.locator('section').count(),pg.evaluate('document.body.scrollWidth'))
 pg.set_viewport_size(dict(width=390,height=844))
 print(pg.evaluate('document.body.scrollWidth'))
 pg.set_viewport_size(dict(width=1160,height=950))
 pg.add_style_tag(content='nav,header,section:not(:first-of-type){display:none!important}body{font-size:10pt}main{margin:0;padding:0}section{break-before:auto!important}h1{font-size:24pt;margin-top:8px}h2{font-size:16pt}section>p{break-inside:avoid}h2{break-after:avoid}li{break-inside:avoid}body{background:white}td,th{font-size:9pt}a{color:inherit;text-decoration:none}')
 pg.evaluate("for(const a of document.querySelectorAll('a')) if(!a.href.startsWith('http'))a.removeAttribute('href')")
 pg.pdf(path='SYNTHESE.pdf',format='A4',print_background=True,margin=dict(top='17mm',bottom='17mm',left='16mm',right='16mm'),display_header_footer=True,header_template='<div></div>',footer_template='<div style="font-size:9px;color:#234667;margin:auto">NIMFACTORY  •  AUDIT DU 01.01.2027     /     <span class="pageNumber"></span>     /     <span class="totalPages"></span></div>')
 br.close()

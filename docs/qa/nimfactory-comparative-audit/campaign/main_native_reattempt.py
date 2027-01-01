from main_native import *
if (D/'wave-b-core-alternatives.json').exists() and json.loads((D/'wave-b-core-alternatives.json').read_text())['rc']:
 run('wave-b-core-ca','bash scripts/test_wave_b_m1.sh core',src=S.with_name('waveb-main'))

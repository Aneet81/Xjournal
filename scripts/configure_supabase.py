#!/usr/bin/env python3
"""Load only public Supabase settings from environment or an ignored dotenv file."""
import os, pathlib, re, sys
values = {}
source = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else '.env.local')
if source.exists():
    for line in source.read_text().splitlines():
        key, sep, value = line.partition('=')
        if sep and key.strip() in ('SUPABASE_URL', 'SUPABASE_PUBLISHABLE_KEY'):
            values[key.strip()] = value.strip().strip('\"\'')
for key in ('SUPABASE_URL', 'SUPABASE_PUBLISHABLE_KEY'):
    if key in os.environ:
        values[key] = os.environ[key]
if values.get('SUPABASE_URL') == 'https://your-project.supabase.co' or not re.fullmatch(r'https://[a-z0-9-]+\.supabase\.co', values.get('SUPABASE_URL', '')):
    sys.exit('Set SUPABASE_URL to your HTTPS Supabase project URL.')
if 'replace_me' in values.get('SUPABASE_PUBLISHABLE_KEY', '') or not re.fullmatch(r'sb_publishable_[A-Za-z0-9_-]+', values.get('SUPABASE_PUBLISHABLE_KEY', '')):
    sys.exit('Use a publishable key only. Secret and service-role keys are rejected.')
output = pathlib.Path('Config/Supabase.local.xcconfig')
output.write_text('\n'.join(k + ' = ' + v.replace('//', '/$()/') for k, v in values.items()) + '\n')
output.chmod(0o600)
print('Public Supabase build configuration written. No secrets read or copied.')

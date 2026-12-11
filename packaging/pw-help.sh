#!/bin/bash
export PATH=/usr/local/bin:$PATH
echo "=== @playwright/mcp 全部参数 ==="
npx -y @playwright/mcp@latest --help 2>&1 | head -70

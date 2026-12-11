// 这个目录不是 ARTEX 程序的一部分，是红队知识库（engagements / pocs / runs / toolkit）。
// 单独成模块，让主模块的 ./... 不再跨进来扫描：
//   - pocs 下按「目标/漏洞」命名，目录名含中文，Go 无法当作 import path（malformed import path）
//   - 一个 poc.go 就能把 `go list/vet/test ./...` 整条命令打断
// 注意：本模块不参与构建，不要在这里放需要被 artex.exe 编译的代码。
module artex-redteam-knowledge

go 1.26.3

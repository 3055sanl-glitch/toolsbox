# 个人工作台常用命令

# 开发：编译后端 + SwiftUI，直接跑原生 App
dev:
    cargo build --bin server
    cd src-swift && swift build --disable-sandbox
    open "dist/个人工作台.app"

# 打包 .app + .dmg（debug）
app:
    bash scripts/build_swift_app.sh debug

# 打包 .app + .dmg（release）
release:
    bash scripts/build_swift_app.sh release

# 跑全部测试
test:
    cargo test --workspace

# License 卡口
licenses:
    cargo deny check licenses

# 代码检查
lint:
    cargo clippy --workspace --all-targets -- -D warnings

# 黄历构建期生成（需 pip install lunar_python）
almanac:
    python3 tools/gen_almanac.py
    python3 tools/gen_almanac.py --check 100

# 坚果云探针（需设置环境变量）
probe:
    python3 tools/jianguoyun_probe.py

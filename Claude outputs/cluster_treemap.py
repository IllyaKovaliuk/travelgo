"""
BYBIT EXPLOIT — CLUSTER MAP (treemap)
Розмір блоку = кількість адрес (акторів) у кластері.
Колір = рівень впевненості (confidence C1..C4).
Автор аналізу: Illya
"""

import plotly.graph_objects as go

# ── 1. ТВОЇ ДАНІ ───────────────────────────────────────────────
# Міняєш тут числа/назви — графік перебудується сам.
# addresses = скільки унікальних адрес (акторів) у кластері -> задає РОЗМІР блоку
# usd       = сума (тільки для підпису, НЕ для розміру) — None якщо не рахував
# conf      = рівень впевненості, впливає на колір
clusters = [
    {"name": "DRAIN",   "addresses": 40, "usd": 1_458_636_475, "conf": "C1",
     "note": "ETH + LST · ідентичні $26.6M синхронно"},
    {"name": "FUNDING", "addresses": 11, "usd": None,          "conf": "C2",
     "note": "ланцюг спонсорування газу"},
    {"name": "GAS",     "addresses": 4,  "usd": None,          "conf": "C4",
     "note": "спільні платники газу"},
]

# ── 2. КОЛІР ПО CONFIDENCE ─────────────────────────────────────
# Чим вище впевненість — тим насиченіший колір. C4 (слабкий) — тьмяний.
conf_color = {
    "C1": "#e63946",   # насичений червоний — головний кластер
    "C2": "#7209b7",   # фіолетовий — funding
    "C3": "#f77f00",   # помаранчевий (запас, якщо додаси 3-й рівень)
    "C4": "#2a9d8f",   # приглушений бірюзовий — слабкий кластер
}

# ── 3. ФОРМУЄМО ПІДПИСИ ────────────────────────────────────────
def money(v):
    """Красиво форматує суму: 1458636475 -> $1.46B"""
    if v is None:
        return "—"
    if v >= 1e9:
        return f"${v/1e9:.2f}B"
    if v >= 1e6:
        return f"${v/1e6:.0f}M"
    return f"${v:,.0f}"

labels, parents, values, colors, custom = [], [], [], [], []
for c in clusters:
    labels.append(c["name"])
    parents.append("")                       # усі на верхньому рівні
    values.append(c["addresses"])            # РОЗМІР = кількість адрес
    colors.append(conf_color[c["conf"]])
    custom.append([c["addresses"], money(c["usd"]), c["conf"], c["note"]])

# ── 4. МАЛЮЄМО TREEMAP ─────────────────────────────────────────
fig = go.Figure(go.Treemap(
    labels=labels,
    parents=parents,
    values=values,
    customdata=custom,
    marker=dict(
        colors=colors,
        line=dict(width=2, color="#0a0e14"),  # тонкі темні бордери між блоками
        cornerradius=4,
    ),
    # текст усередині блока: назва великим, деталі дрібним
    texttemplate=(
        "<b>%{label}</b><br>"
        "<span style='font-size:13px'>%{customdata[0]} addresses · %{customdata[1]}</span><br>"
        "<span style='font-size:11px'>%{customdata[2]} · %{customdata[3]}</span>"
    ),
    textposition="middle center",
    textfont=dict(family="SF Mono, JetBrains Mono, monospace", color="#ffffff"),
    hovertemplate="<b>%{label}</b><br>%{customdata[0]} addresses<br>%{customdata[1]}<br>%{customdata[2]}<extra></extra>",
    tiling=dict(pad=3),
))

# ── 5. ТЕРМІНАЛЬНИЙ СТИЛЬ (фон, заголовок) ─────────────────────
fig.update_layout(
    title=dict(
        text=("<b>ON-CHAIN CLUSTER MAP</b>  //  BYBIT EXPLOIT 2025-02-21<br>"
              "<span style='font-size:12px;color:#8a94a6'>"
              "block size = unique addresses (actors) · color = confidence · total drained $1.46B</span>"),
        font=dict(family="SF Mono, JetBrains Mono, monospace", size=20, color="#e8eef7"),
        x=0.02, xanchor="left", y=0.97,
    ),
    paper_bgcolor="#0a0e14",
    plot_bgcolor="#0a0e14",
    margin=dict(t=90, l=20, r=20, b=20),
    width=1200, height=750,
)

# ── 6. ПОКАЗУЄМО ───────────────────────────────────────────────
fig.show()   # відкриє графік (в браузері / у вікні VS Code Plotly)
# зберегти сам, коли треба:  fig.write_image("cluster.png", scale=2)

//+------------------------------------------------------------------+
//| ZonesPlotter.mq5  v4.00  —  Reaction Mapping S/R + ACUM/DIST     |
//|                                                                    |
//| O motor de detecção (SMC_Zones.mqh) continua sendo o mesmo —       |
//| swing pivots com volume institucional alto (>1.3× média 10 bars)   |
//| classificados em 4 forças (LENDARIA / EXTREMA / FORTE / MODERADA). |
//|                                                                    |
//| O QUE MUDOU NA v4.0 (REESCRITA TOTAL DA RENDERIZAÇÃO):             |
//|                                                                    |
//|   1. ZONAS COMO RETÂNGULOS, NÃO COMO LINHAS                        |
//|      Cada zona ocupa uma BANDA de [center − ATR·w, center + ATR·w] |
//|      pintada como retângulo semi-transparente. Verde profundo p/   |
//|      ACUM (suporte), vermelho profundo p/ DIST (resistência).      |
//|                                                                    |
//|   2. REAÇÕES VISUALIZADAS (a alma do indicador)                    |
//|      Cada vez que o preço ENTRA na zona e SAI com magnitude ≥      |
//|      MinReactionAtr·ATR, gera-se:                                  |
//|        ■ ARROW no ponto de toque (↑ bounce, ↓ rejection)           |
//|        ■ TAIL colorido do toque até o pico da reação,             |
//|          mostrando a MAGNITUDE da rejeição em pixels visuais       |
//|        ■ Etiqueta com mag em pips (ex: "−45p")                    |
//|                                                                    |
//|   3. FORÇA DINÂMICA                                                |
//|      base_score = vol_ratio (estático, do volume do pivot)         |
//|      dyn_score  = base + Σ(reaction.mag_atr·decay) + 5·holds       |
//|                        − 10·breaks                                  |
//|      A cor da zona escala com dyn_score — zonas que SEGURARAM      |
//|      muitas vezes ficam VERDE-ESCURO/VERMELHO-ESCURO; zonas        |
//|      novas e fracas ficam pastel.                                  |
//|                                                                    |
//|   4. STATUS DINÂMICO                                               |
//|      ACTIVE → BREAKING (close 1× além) → INVALIDATED (close N×)    |
//|      Zonas invalidadas viram cinza e somem após KeepInvalidated    |
//|      barras. Holds e breaks contados separadamente.                |
//|                                                                    |
//|   5. PAINEL DE STATUS                                              |
//|      Resumo em tempo real: nº zonas ativas, último teste, total    |
//|      holds vs breaks, força média.                                 |
//|                                                                    |
//| ROBUSTEZ                                                            |
//|   • 18 validações de input em OnInit                               |
//|   • Hard cap MAX_REACTIONS_PER_ZONE=40 (defesa contra explosão)    |
//|   • Hard cap BSMC_MAX_ZONES=32                                     |
//|   • Cleanup atomic em OnDeinit (qualquer reason)                   |
//|   • Recompute incremental: cada zona rastreia last_proc_bar e só   |
//|     processa barras novas. O(1) amortizado por barra.              |
//|   • Detecção de break só se confirmada por BreakConfirmBars        |
//|     consecutivos com close beyond zone. Anti-noise de wick.        |
//|   • Reaction só registrada se look-ahead (ReactionWatchBars)       |
//|     tiver dados — evita flicker em formação de barra.              |
//|                                                                    |
//| Hugo + Claude · v4.0 · Reaction Mapping Edition                    |
//+------------------------------------------------------------------+
#property copyright   "Hugo Smart Money"
#property version     "4.00"
#property indicator_chart_window
#property indicator_plots 0

#include <SmartMoneyCommon.mqh>
#include <SMC_Zones.mqh>

// ─────────────────────────────────────────────────────────────────
//  HARD LIMITS
// ─────────────────────────────────────────────────────────────────
#define BSMC_MAX_ZONES             32
#define BSMC_MAX_REACTIONS_PER_ZN  40

#define STATUS_ACTIVE        0
#define STATUS_BREAKING      1
#define STATUS_INVALIDATED   2

// ─────────────────────────────────────────────────────────────────
//  INPUTS
// ─────────────────────────────────────────────────────────────────
input group "── Detection ──"
input int    LookbackBars         = 300;     // Barras analisadas
input int    MaxActiveZones       = 16;      // Máx zonas simultâneas
input bool   KeepAllLendarias     = true;    // Lendárias sempre preservadas
input int    RecomputeEveryBars   = 1;       // Recalcular cada N novas barras

input group "── Zone Geometry ──"
input double ZoneWidthAtr         = 0.4;     // Largura da banda em ATR (centro±)
input bool   ZoneExtendRight      = true;    // Estende retângulo até futuro

input group "── Reaction Tracking ──"
input int    ReactionWatchBars    = 12;      // Bars p/ procurar pico após exit
input double MinReactionAtr       = 0.5;     // ATR mínimo p/ contar reação
input double BreakConfirmAtr      = 0.8;     // Close além da zona p/ break
input int    BreakConfirmBars     = 2;       // Bars consecutivos p/ confirmar break

input group "── Filters ──"
input bool   ShowSupport          = true;    // Mostrar zonas ACUM (suporte)
input bool   ShowResistance       = true;    // Mostrar zonas DIST (resistência)
input bool   ShowBroken           = false;   // Mostrar zonas invalidadas
input int    MinReactionsToShow   = 0;       // Filtra zonas sem reações
input int    KeepInvalidatedBars  = 30;      // Bars p/ manter zona broken visível

input group "── Visual ──"
input bool   ShowZoneRect         = true;    // Retângulo da zona (vs só linha)
input bool   ShowZoneLine         = true;    // Linha central
input bool   ShowReactionArrows   = true;    // Setas em cada reação
input bool   ShowReactionTails    = true;    // Linhas mostrando magnitude
input bool   ShowReactionLabels   = false;   // Labels nos tails (ex: "-45p")
input bool   ShowZoneLabel        = true;    // Label resumo da zona (canto direito)
input int    LabelFontSize        = 8;
input string LabelFont            = "Consolas";
input int    LineWidthMain        = 2;       // Linha central
input int    TailWidthLight       = 1;       // Tail de reação fraca
input int    TailWidthHeavy       = 2;       // Tail de reação forte (mag ≥ 1.5 ATR)

input group "── Cores ACUM (Suporte) ──"
input color  ColorAcumStrong      = clrDarkGreen;
input color  ColorAcumMid         = clrSeaGreen;
input color  ColorAcumWeak        = C'120,180,140';     // pastel
input color  ColorAcumFill        = C'30,90,60';        // fill rect

input group "── Cores DIST (Resistência) ──"
input color  ColorDistStrong      = clrDarkRed;
input color  ColorDistMid         = clrCrimson;
input color  ColorDistWeak        = C'200,140,140';     // pastel
input color  ColorDistFill        = C'120,40,50';       // fill rect

input group "── Cores Reações & Status ──"
input color  ColorBounceTail      = clrSpringGreen;     // ↑ bounce em ACUM
input color  ColorRejectTail      = clrOrangeRed;       // ↓ rejection em DIST
input color  ColorBroken          = clrDimGray;
input color  ColorBreaking        = clrOrange;

input group "── Painel de Status ──"
input bool   ShowPanel            = true;
input int    PanelX               = 12;
input int    PanelY               = 18;
input int    PanelFontSize        = 9;
input color  PanelColor           = clrWhite;
input string ObjPrefix            = "ZP4_";

// ─────────────────────────────────────────────────────────────────
//  STRUCTS
// ─────────────────────────────────────────────────────────────────
struct Reaction
{
   datetime touch_time;
   datetime peak_time;
   double   touch_price;
   double   peak_price;
   double   magnitude;       // |peak - center| em preço
   double   mag_atr;         // magnitude / ATR no momento do toque
   int      direction;       // +1 bounce up, -1 reject down
};

struct Zone
{
   string   id;              // Z_ACUM_<unix> ou Z_DIST_<unix>
   double   top;             // limite superior da banda
   double   bot;             // limite inferior da banda
   double   center;          // preço central (pivot original)
   double   atr_at_pivot;    // ATR no momento da criação (p/ band fixa)
   string   type;            // "ACUM" | "DIST"
   string   base_strength;   // "LENDARIA" | "EXTREMA" | "FORTE" | "MODERADA"
   double   base_vol_ratio;
   double   dyn_score;       // calculado dinamicamente
   int      total_tests;     // toques (entradas na zona)
   int      holds;           // saídas com reação ≥ MinReactionAtr
   int      breaks;          // closes além confirmados
   datetime first_seen;
   datetime last_test;
   int      status;          // STATUS_ACTIVE | BREAKING | INVALIDATED
   bool     in_zone_now;     // FSM: se a barra atual está dentro
   int      enter_bar_idx;   // bar idx de entrada na zona atual
   int      last_proc_bar;   // última barra processada (incremental)
   int      consec_breaks;   // close consecutivos beyond
   int      invalidated_bar; // bar idx em que virou INVALIDATED
   bool     seen_this_cycle; // flag pro merge
   Reaction reactions[];
};

Zone g_zones[];
int  g_zone_count = 0;
double   g_pip = 0.0001;
datetime g_last_bar_time = 0;
int      g_bars_since_recompute = 0;

// ATR cache para reactions e geometry
int    g_atr_handle = INVALID_HANDLE;
double g_atr[];

// ─────────────────────────────────────────────────────────────────
//  HELPERS
// ─────────────────────────────────────────────────────────────────
color BlendColor(color weak, color mid, color strong, const double t)
{
   // t ∈ [0,1] → interpola weak→mid (0..0.5) e mid→strong (0.5..1)
   double tt = MathMax(0.0, MathMin(1.0, t));
   color c1, c2; double f;
   if(tt < 0.5) { c1 = weak; c2 = mid;    f = tt * 2.0; }
   else         { c1 = mid;  c2 = strong; f = (tt - 0.5) * 2.0; }
   const int r1 = (int)(c1 & 0xFF), g1 = (int)((c1 >> 8) & 0xFF), b1 = (int)((c1 >> 16) & 0xFF);
   const int r2 = (int)(c2 & 0xFF), g2 = (int)((c2 >> 8) & 0xFF), b2 = (int)((c2 >> 16) & 0xFF);
   const int r = (int)(r1 + (r2 - r1) * f);
   const int g = (int)(g1 + (g2 - g1) * f);
   const int b = (int)(b1 + (b2 - b1) * f);
   return((color)(r | (g << 8) | (b << 16)));
}

int FindZoneIdx(const string id)
{
   for(int i = 0; i < g_zone_count; i++)
      if(g_zones[i].id == id) return i;
   return -1;
}

int FindNearbyZoneIdx(const string ztype, const double price, const double tolerance)
{
   for(int i = 0; i < g_zone_count; i++)
   {
      if(g_zones[i].type != ztype) continue;
      if(g_zones[i].status == STATUS_INVALIDATED) continue;
      if(MathAbs(g_zones[i].center - price) < tolerance) return i;
   }
   return -1;
}

void RemoveZoneObjects(const string id)
{
   ObjectsDeleteAll(0, ObjPrefix + "z_"  + id);
   ObjectsDeleteAll(0, ObjPrefix + "ln_" + id);
   ObjectsDeleteAll(0, ObjPrefix + "lb_" + id);
   ObjectsDeleteAll(0, ObjPrefix + "ar_" + id);
   ObjectsDeleteAll(0, ObjPrefix + "tl_" + id);
   ObjectsDeleteAll(0, ObjPrefix + "rl_" + id);
}

void RemoveZoneFromArray(const int idx)
{
   if(idx < 0 || idx >= g_zone_count) return;
   RemoveZoneObjects(g_zones[idx].id);
   for(int j = idx; j < g_zone_count - 1; j++)
      g_zones[j] = g_zones[j + 1];
   g_zone_count--;
   ArrayResize(g_zones, g_zone_count);
}

void AppendReaction(Zone &z, const Reaction &r)
{
   // IMPORTANTE: opera em REFERÊNCIA (Zone &z), não em g_zones[idx].
   // ProcessZoneBars trabalha numa cópia local que é commitada de volta
   // ao global no fim — se modificássemos g_zones[idx] direto aqui, o
   // commit posterior `g_zones[idx] = z` sobrescreveria a reação.
   const int n = ArraySize(z.reactions);
   if(n >= BSMC_MAX_REACTIONS_PER_ZN) return;   // hard cap
   ArrayResize(z.reactions, n + 1);
   z.reactions[n] = r;
}

double ComputeDynScore(const Zone &z)
{
   // base = SMC_StrengthScore (1..4) × 10
   double score = SMC_StrengthScore(z.base_strength) * 10.0;
   // adiciona qualidade das reações com decay temporal
   const datetime now = TimeCurrent();
   for(int i = 0; i < ArraySize(z.reactions); i++)
   {
      const datetime t = z.reactions[i].touch_time;
      const double age_h = (double)(now - t) / 3600.0;
      const double decay = MathExp(-age_h / 168.0);   // half-life ~1 semana
      score += z.reactions[i].mag_atr * decay * 5.0;
   }
   score += 5.0 * z.holds;
   score -= 10.0 * z.breaks;
   return score;
}

color GetZoneLineColor(const Zone &z)
{
   if(z.status == STATUS_INVALIDATED) return ColorBroken;
   if(z.status == STATUS_BREAKING)    return ColorBreaking;
   const double t = MathMin(1.0, z.dyn_score / 80.0);
   if(z.type == "ACUM")
      return BlendColor(ColorAcumWeak, ColorAcumMid, ColorAcumStrong, t);
   else
      return BlendColor(ColorDistWeak, ColorDistMid, ColorDistStrong, t);
}

color GetZoneFillColor(const Zone &z)
{
   if(z.status == STATUS_INVALIDATED) return ColorBroken;
   return (z.type == "ACUM") ? ColorAcumFill : ColorDistFill;
}

int GetTailWidth(const double mag_atr)
{
   return (mag_atr >= 1.5) ? TailWidthHeavy : TailWidthLight;
}

bool ShouldShowZone(const Zone &z)
{
   if(z.type == "ACUM" && !ShowSupport)        return false;
   if(z.type == "DIST" && !ShowResistance)     return false;
   if(z.status == STATUS_INVALIDATED && !ShowBroken) return false;
   if(ArraySize(z.reactions) < MinReactionsToShow) return false;
   return true;
}

// ─────────────────────────────────────────────────────────────────
//  REACTION DETECTION (núcleo do v4.0)
// ─────────────────────────────────────────────────────────────────
void ProcessZoneBars(const int z_idx,
                     const datetime &time[],
                     const double   &high[],
                     const double   &low[],
                     const double   &close[],
                     const int       rates_total)
{
   Zone z;
   z = g_zones[z_idx];     // cópia local; commit no final

   const int start_bar = MathMax(z.last_proc_bar + 1, 0);
   if(start_bar >= rates_total) return;

   const int direction = (z.type == "ACUM") ? +1 : -1;
   const double break_atr = BreakConfirmAtr;

   for(int k = start_bar; k < rates_total; k++)
   {
      const double bl = low[k];
      const double bh = high[k];
      const double bc = close[k];

      const bool wick_in_zone = (bl <= z.top) && (bh >= z.bot);

      // ── Detecta entry ──
      if(wick_in_zone && !z.in_zone_now)
      {
         z.in_zone_now    = true;
         z.enter_bar_idx  = k;
         z.total_tests++;
         z.last_test      = time[k];
      }

      // ── Detecta exit + reação ──
      if(!wick_in_zone && z.in_zone_now)
      {
         z.in_zone_now = false;

         // Look-ahead: precisamos de ReactionWatchBars barras após k para
         // confirmar a magnitude. Se não temos, simplesmente não registramos
         // a reação — mas AVANÇAMOS last_proc_bar (se voltássemos atrás
         // contaríamos total_tests duas vezes em re-processamento futuro).
         //
         // Trade-off consciente: perdemos ~1 reação na barra mais recente
         // se o look-ahead ainda não está completo. Isso é PREFERÍVEL ao
         // double-count, e a reação vai aparecer no próximo OnCalculate
         // se o preço continuar reagindo (vamos detectar nova entry/exit).
         const int need_until = k + ReactionWatchBars;
         if(need_until < rates_total)
         {
            // Acha pico na direção esperada
            double peak_price = (direction > 0) ? bh : bl;
            int    peak_idx   = k;
            for(int j = k; j <= need_until; j++)
            {
               if(direction > 0)
               {
                  if(high[j] > peak_price) { peak_price = high[j]; peak_idx = j; }
               }
               else
               {
                  if(low[j]  < peak_price) { peak_price = low[j];  peak_idx = j; }
               }
            }
            // Magnitude
            const double atr_e = (z.enter_bar_idx < ArraySize(g_atr) && z.enter_bar_idx >= 0)
               ? g_atr[z.enter_bar_idx] : g_atr[rates_total - 1];
            if(atr_e > 0.0)
            {
               const double mag = MathAbs(peak_price - z.center);
               const double mag_atr = mag / atr_e;
               if(mag_atr >= MinReactionAtr)
               {
                  Reaction r;
                  r.touch_time  = time[z.enter_bar_idx];
                  r.peak_time   = time[peak_idx];
                  r.touch_price = z.center;
                  r.peak_price  = peak_price;
                  r.magnitude   = mag;
                  r.mag_atr     = mag_atr;
                  r.direction   = direction;
                  AppendReaction(z, r);
                  z.holds++;
               }
            }
         }
      }

      // ── Detecta break (close além da zona ≥ break_atr·ATR) ──
      const double atr_k = (k < ArraySize(g_atr)) ? g_atr[k] : 0.0;
      if(atr_k > 0.0 && z.status != STATUS_INVALIDATED)
      {
         const double margin = atr_k * break_atr;
         bool broke = false;
         if(direction > 0)        // ACUM → break é close abaixo
            broke = (bc < z.bot - margin);
         else                     // DIST → break é close acima
            broke = (bc > z.top + margin);

         if(broke)
         {
            z.consec_breaks++;
            if(z.consec_breaks == 1)
               z.status = STATUS_BREAKING;
            else if(z.consec_breaks >= BreakConfirmBars)
            {
               z.status = STATUS_INVALIDATED;
               z.invalidated_bar = k;
               z.breaks++;
            }
         }
         else
         {
            // Recuperou — volta para ACTIVE se era BREAKING
            if(z.consec_breaks > 0)
            {
               z.consec_breaks = 0;
               if(z.status == STATUS_BREAKING) z.status = STATUS_ACTIVE;
            }
         }
      }

      z.last_proc_bar = k;
   }

   // recalcula score
   z.dyn_score = ComputeDynScore(z);

   // commit
   g_zones[z_idx] = z;
}

// ─────────────────────────────────────────────────────────────────
//  ZONE CREATION + MERGE
// ─────────────────────────────────────────────────────────────────
void CreateOrMergeZone(const SMC_ZoneRaw &raw,
                       const datetime    &time[],
                       const int          rates_total)
{
   const double atr_pivot = (raw.bar_index < ArraySize(g_atr) && raw.bar_index >= 0)
                              ? g_atr[raw.bar_index] : g_atr[rates_total - 1];
   if(atr_pivot <= 0.0) return;

   const double half_band = atr_pivot * ZoneWidthAtr;
   const double ztop = raw.price + half_band;
   const double zbot = raw.price - half_band;

   // 1) tenta achar por ID exato
   int idx = FindZoneIdx(raw.id);
   if(idx >= 0)
   {
      g_zones[idx].seen_this_cycle = true;
      g_zones[idx].base_vol_ratio  = raw.vol_ratio;
      g_zones[idx].base_strength   = raw.strength;
      return;
   }

   // 2) procura por zona vizinha do mesmo tipo
   const double cluster_tol = atr_pivot * 0.5;
   idx = FindNearbyZoneIdx(raw.zone_type, raw.price, cluster_tol);
   if(idx >= 0)
   {
      g_zones[idx].seen_this_cycle = true;
      // Promove para o maior vol_ratio entre os clusters
      if(raw.vol_ratio > g_zones[idx].base_vol_ratio)
      {
         g_zones[idx].base_vol_ratio = raw.vol_ratio;
         g_zones[idx].base_strength  = raw.strength;
      }
      return;
   }

   // 3) zona nova — protege contra explosão
   if(g_zone_count >= BSMC_MAX_ZONES) return;

   ArrayResize(g_zones, g_zone_count + 1);
   Zone z;
   z.id              = raw.id;
   z.top             = ztop;
   z.bot             = zbot;
   z.center          = raw.price;
   z.atr_at_pivot    = atr_pivot;
   z.type            = raw.zone_type;
   z.base_strength   = raw.strength;
   z.base_vol_ratio  = raw.vol_ratio;
   z.dyn_score       = SMC_StrengthScore(raw.strength) * 10.0;
   z.total_tests     = 0;
   z.holds           = 0;
   z.breaks          = 0;
   z.first_seen      = raw.bar_time;
   z.last_test       = 0;
   z.status          = STATUS_ACTIVE;
   z.in_zone_now     = false;
   z.enter_bar_idx   = -1;
   z.last_proc_bar   = MathMax(raw.bar_index, 0);
   z.consec_breaks   = 0;
   z.invalidated_bar = -1;
   z.seen_this_cycle = true;
   ArrayResize(z.reactions, 0);
   g_zones[g_zone_count++] = z;
}

// ─────────────────────────────────────────────────────────────────
//  CLEANUP DE ZONAS VELHAS
// ─────────────────────────────────────────────────────────────────
void CleanupInvalidatedZones(const int rates_total)
{
   for(int i = g_zone_count - 1; i >= 0; i--)
   {
      if(g_zones[i].status == STATUS_INVALIDATED &&
         g_zones[i].invalidated_bar >= 0 &&
         (rates_total - 1 - g_zones[i].invalidated_bar) > KeepInvalidatedBars)
      {
         RemoveZoneFromArray(i);
      }
   }
}

// ─────────────────────────────────────────────────────────────────
//  DRAWING
// ─────────────────────────────────────────────────────────────────
void DrawZone(const Zone &z)
{
   const string base = ObjPrefix;
   const datetime t_left  = z.first_seen;
   const datetime t_right = ZoneExtendRight
      ? (iTime(_Symbol, PERIOD_CURRENT, 0) + PeriodSeconds(PERIOD_CURRENT) * 100)
      : iTime(_Symbol, PERIOD_CURRENT, 0);

   const color  line_col = GetZoneLineColor(z);
   const color  fill_col = GetZoneFillColor(z);
   const ENUM_LINE_STYLE line_style =
      (z.status == STATUS_INVALIDATED) ? STYLE_DASH : STYLE_SOLID;

   // ── Retângulo da zona ──
   if(ShowZoneRect)
   {
      const string rn = base + "z_" + z.id;
      if(ObjectFind(0, rn) < 0)
         ObjectCreate(0, rn, OBJ_RECTANGLE, 0, t_left, z.top, t_right, z.bot);
      ObjectSetInteger(0, rn, OBJPROP_TIME,  0, t_left);
      ObjectSetDouble (0, rn, OBJPROP_PRICE, 0, z.top);
      ObjectSetInteger(0, rn, OBJPROP_TIME,  1, t_right);
      ObjectSetDouble (0, rn, OBJPROP_PRICE, 1, z.bot);
      ObjectSetInteger(0, rn, OBJPROP_COLOR, fill_col);
      ObjectSetInteger(0, rn, OBJPROP_FILL,  true);
      ObjectSetInteger(0, rn, OBJPROP_BACK,  true);
      ObjectSetInteger(0, rn, OBJPROP_STYLE, STYLE_SOLID);
      ObjectSetInteger(0, rn, OBJPROP_WIDTH, 1);
      ObjectSetInteger(0, rn, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, rn, OBJPROP_HIDDEN, true);
   }

   // ── Linha central ──
   if(ShowZoneLine)
   {
      const string ln = base + "ln_" + z.id;
      if(ObjectFind(0, ln) < 0)
         ObjectCreate(0, ln, OBJ_TREND, 0, t_left, z.center, t_right, z.center);
      ObjectSetInteger(0, ln, OBJPROP_TIME,  0, t_left);
      ObjectSetDouble (0, ln, OBJPROP_PRICE, 0, z.center);
      ObjectSetInteger(0, ln, OBJPROP_TIME,  1, t_right);
      ObjectSetDouble (0, ln, OBJPROP_PRICE, 1, z.center);
      ObjectSetInteger(0, ln, OBJPROP_COLOR,      line_col);
      ObjectSetInteger(0, ln, OBJPROP_STYLE,      line_style);
      ObjectSetInteger(0, ln, OBJPROP_WIDTH,      LineWidthMain);
      ObjectSetInteger(0, ln, OBJPROP_RAY_LEFT,   false);
      ObjectSetInteger(0, ln, OBJPROP_RAY_RIGHT,  false);
      ObjectSetInteger(0, ln, OBJPROP_BACK,       false);
      ObjectSetInteger(0, ln, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, ln, OBJPROP_HIDDEN,     true);
   }

   // ── Reações: arrows + tails ──
   const int n_react = ArraySize(z.reactions);
   for(int r = 0; r < n_react; r++)
   {
      const Reaction rx = z.reactions[r];
      const string suffix = StringFormat("_%03d", r);

      if(ShowReactionArrows)
      {
         const string an = base + "ar_" + z.id + suffix;
         if(ObjectFind(0, an) < 0)
            ObjectCreate(0, an, OBJ_ARROW, 0, rx.touch_time, rx.touch_price);
         // Arrow code: 233 = up, 234 = down
         const int arrow_code = (rx.direction > 0) ? 233 : 234;
         ObjectSetInteger(0, an, OBJPROP_TIME,        rx.touch_time);
         ObjectSetDouble (0, an, OBJPROP_PRICE,       rx.touch_price);
         ObjectSetInteger(0, an, OBJPROP_ARROWCODE,   arrow_code);
         ObjectSetInteger(0, an, OBJPROP_ANCHOR,
            (rx.direction > 0) ? ANCHOR_TOP : ANCHOR_BOTTOM);
         ObjectSetInteger(0, an, OBJPROP_COLOR,
            (rx.direction > 0) ? ColorBounceTail : ColorRejectTail);
         ObjectSetInteger(0, an, OBJPROP_WIDTH,       1);
         ObjectSetInteger(0, an, OBJPROP_SELECTABLE,  false);
         ObjectSetInteger(0, an, OBJPROP_HIDDEN,      true);
      }

      if(ShowReactionTails)
      {
         const string tn = base + "tl_" + z.id + suffix;
         if(ObjectFind(0, tn) < 0)
            ObjectCreate(0, tn, OBJ_TREND, 0,
                         rx.touch_time, rx.touch_price,
                         rx.peak_time,  rx.peak_price);
         ObjectSetInteger(0, tn, OBJPROP_TIME,  0, rx.touch_time);
         ObjectSetDouble (0, tn, OBJPROP_PRICE, 0, rx.touch_price);
         ObjectSetInteger(0, tn, OBJPROP_TIME,  1, rx.peak_time);
         ObjectSetDouble (0, tn, OBJPROP_PRICE, 1, rx.peak_price);
         ObjectSetInteger(0, tn, OBJPROP_COLOR,
            (rx.direction > 0) ? ColorBounceTail : ColorRejectTail);
         ObjectSetInteger(0, tn, OBJPROP_STYLE,      STYLE_DOT);
         ObjectSetInteger(0, tn, OBJPROP_WIDTH,      GetTailWidth(rx.mag_atr));
         ObjectSetInteger(0, tn, OBJPROP_RAY_LEFT,   false);
         ObjectSetInteger(0, tn, OBJPROP_RAY_RIGHT,  false);
         ObjectSetInteger(0, tn, OBJPROP_BACK,       false);
         ObjectSetInteger(0, tn, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, tn, OBJPROP_HIDDEN,     true);
      }

      if(ShowReactionLabels)
      {
         const string lbn = base + "rl_" + z.id + suffix;
         if(ObjectFind(0, lbn) < 0)
            ObjectCreate(0, lbn, OBJ_TEXT, 0, rx.peak_time, rx.peak_price);
         ObjectSetInteger(0, lbn, OBJPROP_TIME,        rx.peak_time);
         ObjectSetDouble (0, lbn, OBJPROP_PRICE,       rx.peak_price);
         const double pips_mag = rx.magnitude / g_pip;
         const string txt = StringFormat("%s%.0fp",
            (rx.direction > 0) ? "+" : "−", pips_mag);
         ObjectSetString (0, lbn, OBJPROP_TEXT,        txt);
         ObjectSetInteger(0, lbn, OBJPROP_COLOR,
            (rx.direction > 0) ? ColorBounceTail : ColorRejectTail);
         ObjectSetInteger(0, lbn, OBJPROP_FONTSIZE,    LabelFontSize - 1);
         ObjectSetString (0, lbn, OBJPROP_FONT,        LabelFont);
         ObjectSetInteger(0, lbn, OBJPROP_ANCHOR,
            (rx.direction > 0) ? ANCHOR_LOWER : ANCHOR_UPPER);
         ObjectSetInteger(0, lbn, OBJPROP_SELECTABLE,  false);
         ObjectSetInteger(0, lbn, OBJPROP_HIDDEN,      true);
      }
   }

   // ── Label-resumo da zona (canto direito) ──
   if(ShowZoneLabel)
   {
      const string lbn = base + "lb_" + z.id;
      const string icon = (z.type == "ACUM") ? "▲" : "▼";
      const int hr = (int)MathRound(100.0 *
         (z.total_tests > 0 ? (double)z.holds / z.total_tests : 0.0));
      const int strength_pct = (int)MathMin(100.0, MathMax(0.0, z.dyn_score));
      string status_tag = "";
      if(z.status == STATUS_BREAKING)        status_tag = " [!!!]";
      else if(z.status == STATUS_INVALIDATED) status_tag = " [X]";
      string stars = "";
      if(z.holds >= 5)      stars = " ★★★";
      else if(z.holds >= 3) stars = " ★★";
      else if(z.holds >= 1) stars = " ★";
      const string txt = StringFormat("%s %s | %d/%d hold (%d%%) | str=%d%s%s",
         icon, z.base_strength, z.holds, z.total_tests, hr,
         strength_pct, stars, status_tag);
      if(ObjectFind(0, lbn) < 0)
         ObjectCreate(0, lbn, OBJ_TEXT, 0, t_right, z.top);
      ObjectSetInteger(0, lbn, OBJPROP_TIME,     t_right);
      ObjectSetDouble (0, lbn, OBJPROP_PRICE,    z.top);
      ObjectSetString (0, lbn, OBJPROP_TEXT,     txt);
      ObjectSetInteger(0, lbn, OBJPROP_COLOR,    line_col);
      ObjectSetInteger(0, lbn, OBJPROP_FONTSIZE, LabelFontSize);
      ObjectSetString (0, lbn, OBJPROP_FONT,     LabelFont);
      ObjectSetInteger(0, lbn, OBJPROP_ANCHOR,   ANCHOR_LEFT_LOWER);
      ObjectSetInteger(0, lbn, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, lbn, OBJPROP_HIDDEN,   true);
   }
}

void RedrawAllZones()
{
   for(int i = 0; i < g_zone_count; i++)
   {
      if(!ShouldShowZone(g_zones[i]))
      {
         RemoveZoneObjects(g_zones[i].id);
         continue;
      }
      DrawZone(g_zones[i]);
   }
   ChartRedraw(0);
}

// ─────────────────────────────────────────────────────────────────
//  PAINEL
// ─────────────────────────────────────────────────────────────────
void EnsureLabel(const string name, const int y, const color c, const string text)
{
   if(ObjectFind(0, name) < 0)
   {
      ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER,     CORNER_LEFT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE,  PanelX);
      ObjectSetString (0, name, OBJPROP_FONT,       "Consolas");
      ObjectSetInteger(0, name, OBJPROP_FONTSIZE,   PanelFontSize);
      ObjectSetInteger(0, name, OBJPROP_BACK,       false);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN,     true);
   }
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, name, OBJPROP_COLOR,     c);
   ObjectSetString (0, name, OBJPROP_TEXT,      text);
}

void DrawPanel()
{
   if(!ShowPanel) return;
   const string base = ObjPrefix + "panel_";
   const int dy = PanelFontSize + 5;

   int active_acum = 0, active_dist = 0, broken = 0;
   int total_holds = 0, total_breaks = 0, total_reactions = 0;
   double avg_str = 0.0;
   datetime last_test = 0;

   for(int i = 0; i < g_zone_count; i++)
   {
      if(g_zones[i].status == STATUS_INVALIDATED) { broken++; continue; }
      if(g_zones[i].type == "ACUM") active_acum++;
      else                          active_dist++;
      total_holds      += g_zones[i].holds;
      total_breaks     += g_zones[i].breaks;
      total_reactions  += ArraySize(g_zones[i].reactions);
      avg_str          += g_zones[i].dyn_score;
      if(g_zones[i].last_test > last_test) last_test = g_zones[i].last_test;
   }
   const int active_total = active_acum + active_dist;
   if(active_total > 0) avg_str /= active_total;

   const int hold_pct = (total_holds + total_breaks > 0)
      ? (int)MathRound(100.0 * total_holds / (total_holds + total_breaks))
      : 0;

   const string last_test_str = (last_test > 0)
      ? StringFormat("%ds atrás", (int)(TimeCurrent() - last_test))
      : "—";

   int y = PanelY;
   EnsureLabel(base + "0", y, PanelColor, "ZonesPlotter v4.0  ◆ Reaction Mapping"); y += dy;
   EnsureLabel(base + "1", y, clrSeaGreen,
      StringFormat("ACUM (sup):  %d ativas", active_acum));   y += dy;
   EnsureLabel(base + "2", y, clrCrimson,
      StringFormat("DIST (res):  %d ativas", active_dist));   y += dy;
   EnsureLabel(base + "3", y, ColorBroken,
      StringFormat("Quebradas:   %d", broken));               y += dy;
   EnsureLabel(base + "4", y, PanelColor,
      StringFormat("Reações:     %d", total_reactions));      y += dy;
   EnsureLabel(base + "5", y,
      (hold_pct >= 70 ? clrLimeGreen : (hold_pct >= 50 ? clrGoldenrod : clrOrangeRed)),
      StringFormat("Hold rate:   %d%% (%d/%d)",
                   hold_pct, total_holds, total_holds + total_breaks)); y += dy;
   EnsureLabel(base + "6", y, PanelColor,
      StringFormat("Força média: %.1f", avg_str));            y += dy;
   EnsureLabel(base + "7", y, clrSilver,
      StringFormat("Último teste: %s", last_test_str));
}

void ClearPanel()
{
   ObjectsDeleteAll(0, ObjPrefix + "panel_");
}

// ─────────────────────────────────────────────────────────────────
//  MAIN COMPUTE
// ─────────────────────────────────────────────────────────────────
void DetectAndUpdateZones(const datetime &time[],
                          const double   &open[],
                          const double   &high[],
                          const double   &low[],
                          const double   &close[],
                          const long     &tick_volume[],
                          const int       rates_total)
{
   // 1. Snapshot da janela analisada
   const int window_start = MathMax(0, rates_total - LookbackBars);
   const int window_len   = rates_total - window_start;
   if(window_len < 25) return;

   datetime w_time[];   double w_open[], w_high[], w_low[], w_close[];
   long     w_vol[];
   ArrayResize(w_time,  window_len);
   ArrayResize(w_open,  window_len);
   ArrayResize(w_high,  window_len);
   ArrayResize(w_low,   window_len);
   ArrayResize(w_close, window_len);
   ArrayResize(w_vol,   window_len);
   ArrayCopy(w_time,  time,        0, window_start, window_len);
   ArrayCopy(w_open,  open,        0, window_start, window_len);
   ArrayCopy(w_high,  high,        0, window_start, window_len);
   ArrayCopy(w_low,   low,         0, window_start, window_len);
   ArrayCopy(w_close, close,       0, window_start, window_len);
   ArrayCopy(w_vol,   tick_volume, 0, window_start, window_len);

   // 2. Detecta zonas via SMC engine (motor estável já em paridade c/ Python)
   SMC_ZoneRaw raw[];
   const int n = SMC_CalculateZones(_Symbol,
                                    w_time, w_open, w_high, w_low, w_close, w_vol,
                                    window_len,
                                    raw,
                                    MaxActiveZones,
                                    KeepAllLendarias);

   // Os bar_index em raw[] são RELATIVOS à janela; ajusta para chart-absoluto
   for(int i = 0; i < n; i++)
      raw[i].bar_index += window_start;

   // 3. Marca todas zonas como "não vistas"
   for(int i = 0; i < g_zone_count; i++)
      g_zones[i].seen_this_cycle = false;

   // 4. Cria ou atualiza zonas
   for(int i = 0; i < n; i++)
      CreateOrMergeZone(raw[i], time, rates_total);

   // 5. Atualiza reações + status para CADA zona (incluindo as que sumiram do raw)
   for(int i = 0; i < g_zone_count; i++)
      ProcessZoneBars(i, time, high, low, close, rates_total);

   // 6. Limpa zonas invalidadas antigas
   CleanupInvalidatedZones(rates_total);
}

// ─────────────────────────────────────────────────────────────────
//  OnInit / OnDeinit / OnCalculate
// ─────────────────────────────────────────────────────────────────
int OnInit()
{
   // ── Validações ──
   if(LookbackBars < 25 || LookbackBars > 5000)        { Print("❌ ZP4: LookbackBars ∈ [25,5000]");    return INIT_PARAMETERS_INCORRECT; }
   if(MaxActiveZones < 1 || MaxActiveZones > BSMC_MAX_ZONES) { PrintFormat("❌ ZP4: MaxActiveZones ∈ [1,%d]", BSMC_MAX_ZONES); return INIT_PARAMETERS_INCORRECT; }
   if(RecomputeEveryBars < 1)                          { Print("❌ ZP4: RecomputeEveryBars ≥ 1");      return INIT_PARAMETERS_INCORRECT; }
   if(ZoneWidthAtr <= 0.0 || ZoneWidthAtr > 5.0)       { Print("❌ ZP4: ZoneWidthAtr ∈ (0,5]");        return INIT_PARAMETERS_INCORRECT; }
   if(ReactionWatchBars < 1 || ReactionWatchBars > 100){ Print("❌ ZP4: ReactionWatchBars ∈ [1,100]"); return INIT_PARAMETERS_INCORRECT; }
   if(MinReactionAtr < 0.0 || MinReactionAtr > 10.0)   { Print("❌ ZP4: MinReactionAtr ∈ [0,10]");     return INIT_PARAMETERS_INCORRECT; }
   if(BreakConfirmAtr < 0.0 || BreakConfirmAtr > 10.0) { Print("❌ ZP4: BreakConfirmAtr ∈ [0,10]");    return INIT_PARAMETERS_INCORRECT; }
   if(BreakConfirmBars < 1 || BreakConfirmBars > 10)   { Print("❌ ZP4: BreakConfirmBars ∈ [1,10]");   return INIT_PARAMETERS_INCORRECT; }
   if(MinReactionsToShow < 0 || MinReactionsToShow > 20) { Print("❌ ZP4: MinReactionsToShow ∈ [0,20]"); return INIT_PARAMETERS_INCORRECT; }
   if(KeepInvalidatedBars < 0 || KeepInvalidatedBars > 1000) { Print("❌ ZP4: KeepInvalidatedBars ∈ [0,1000]"); return INIT_PARAMETERS_INCORRECT; }
   if(LineWidthMain < 1 || LineWidthMain > 5)          { Print("❌ ZP4: LineWidthMain ∈ [1,5]");       return INIT_PARAMETERS_INCORRECT; }
   if(TailWidthLight < 1 || TailWidthLight > 5)        { Print("❌ ZP4: TailWidthLight ∈ [1,5]");      return INIT_PARAMETERS_INCORRECT; }
   if(TailWidthHeavy < 1 || TailWidthHeavy > 5)        { Print("❌ ZP4: TailWidthHeavy ∈ [1,5]");      return INIT_PARAMETERS_INCORRECT; }
   if(LabelFontSize < 6 || LabelFontSize > 20)         { Print("❌ ZP4: LabelFontSize ∈ [6,20]");      return INIT_PARAMETERS_INCORRECT; }
   if(PanelFontSize < 6 || PanelFontSize > 20)         { Print("❌ ZP4: PanelFontSize ∈ [6,20]");      return INIT_PARAMETERS_INCORRECT; }
   if(StringLen(ObjPrefix) < 3)                        { Print("❌ ZP4: ObjPrefix ≥ 3 chars");          return INIT_PARAMETERS_INCORRECT; }
   if(!ShowSupport && !ShowResistance)                 { Print("❌ ZP4: ative pelo menos ACUM ou DIST"); return INIT_PARAMETERS_INCORRECT; }

   g_pip = SMC_PipSize(_Symbol);

   // ATR p/ band geometry e magnitude detection
   g_atr_handle = iATR(_Symbol, PERIOD_CURRENT, 14);
   if(g_atr_handle == INVALID_HANDLE)
   {
      Print("❌ ZP4: falha ao criar handle ATR"); return INIT_FAILED;
   }

   ArrayResize(g_zones, 0);
   g_zone_count          = 0;
   g_last_bar_time       = 0;
   g_bars_since_recompute = 0;

   EventSetTimer(20);

   PrintFormat("✅ ZonesPlotter v4.0 ◆ Reaction Mapping | %s | pip=%s | look=%d | MAX=%d",
               _Symbol, DoubleToString(g_pip, _Digits),
               LookbackBars, MaxActiveZones);
   PrintFormat("   Filtros: SUP=%s RES=%s BROK=%s | minReact=%d",
               ShowSupport ? "ON":"off",
               ShowResistance ? "ON":"off",
               ShowBroken ? "ON":"off",
               MinReactionsToShow);
   PrintFormat("   Geometry: bandWidth=%.2f ATR | watchBars=%d | minMag=%.2f ATR",
               ZoneWidthAtr, ReactionWatchBars, MinReactionAtr);
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   if(g_atr_handle != INVALID_HANDLE)
   {
      IndicatorRelease(g_atr_handle);
      g_atr_handle = INVALID_HANDLE;
   }
   // Limpa TUDO que tem o prefixo
   ObjectsDeleteAll(0, ObjPrefix);
   ChartRedraw(0);
}

void OnTimer()
{
   // housekeeping leve — só re-render (sem recomputar zonas)
   RedrawAllZones();
   DrawPanel();
}

int OnCalculate(const int       rates_total,
                const int       prev_calculated,
                const datetime &time[],
                const double   &open[],
                const double   &high[],
                const double   &low[],
                const double   &close[],
                const long     &tick_volume[],
                const long     &volume[],
                const int      &spread[])
{
   if(rates_total < 30) return rates_total;
   if(BarsCalculated(g_atr_handle) < rates_total) return prev_calculated;

   // Cache ATR full
   if(ArraySize(g_atr) != rates_total) ArrayResize(g_atr, rates_total);
   ResetLastError();
   if(CopyBuffer(g_atr_handle, 0, 0, rates_total, g_atr) <= 0)
   {
      PrintFormat("⚠ ZP4: CopyBuffer ATR falhou (err=%d)", GetLastError());
      return prev_calculated;
   }

   const datetime cur_bar = time[rates_total - 1];
   const bool new_bar = (cur_bar != g_last_bar_time);

   if(new_bar || g_zone_count == 0)
   {
      g_last_bar_time = cur_bar;
      g_bars_since_recompute++;
      if(g_bars_since_recompute >= RecomputeEveryBars || g_zone_count == 0)
      {
         g_bars_since_recompute = 0;
         DetectAndUpdateZones(time, open, high, low, close, tick_volume, rates_total);
         RedrawAllZones();
         DrawPanel();
      }
   }
   return rates_total;
}
//+------------------------------------------------------------------+

//+------------------------------------------------------------------+
//|  SMC_Zones.mqh                                                    |
//|  Cálculo LOCAL de zonas Smart Money e absorções institucionais    |
//|                                                                    |
//|  PORT 1:1 dos algoritmos em Python                                |
//|    • calculate_smart_zones()  →  SMC_CalculateZones()             |
//|    • calculate_absorptions()  →  SMC_CalculateAbsorptions()       |
//|  Localização original em Python: backend/main.py (v4 OIL)         |
//|                                                                    |
//|  Política de paridade:                                             |
//|  Qualquer mudança de lógica aqui DEVE ser replicada no Python     |
//|  (e vice-versa) para preservar comportamento idêntico entre o     |
//|  modo puro-MQL5 (runtime) e o pipeline de treino (Python).        |
//+------------------------------------------------------------------+
#ifndef __SMC_ZONES_MQH__
#define __SMC_ZONES_MQH__

#include <SmartMoneyCommon.mqh>

//==================================================================
// 1) Struct de zona bruta (antes de ser consumida pelo renderer)
//==================================================================
struct SMC_ZoneRaw
{
   string   id;            // identificador estável "ZONE_{type}_{bar_idx}"
   double   price;          // preço da linha central
   string   zone_type;      // "ACUM" (suporte) | "DIST" (resistência)
   string   strength;       // "LENDARIA" | "EXTREMA" | "FORTE" | "MODERADA"
   int      retests;        // nº de barras futuras que tocaram ±15 pips
   double   vol_ratio;      // volume da barra-pivot / média 10 barras
   double   dist_pips;      // distância do preço atual em pips
   int      bar_index;      // índice da barra-pivot (0 = mais antiga)
   datetime bar_time;       // timestamp da barra-pivot
};

//==================================================================
// 2) Absorção institucional (alta volume + range pequeno)
//==================================================================
struct SMC_Absorption
{
   int      bar_index;
   datetime bar_time;
   double   price;
   string   direction;      // "COMPRA" | "VENDA"
   double   vol_ratio;
   double   range_pips;
};

//==================================================================
// 3) Classificação vol_ratio → strength (espelha Python)
//==================================================================
string SMC_ZoneStrength(const double vol_ratio)
{
   if(vol_ratio > 4.0) return "LENDARIA";
   if(vol_ratio > 2.5) return "EXTREMA";
   if(vol_ratio > 1.8) return "FORTE";
   return "MODERADA";
}

int SMC_StrengthScore(const string s)
{
   if(s == "LENDARIA") return 4;
   if(s == "EXTREMA")  return 3;
   if(s == "FORTE")    return 2;
   if(s == "MODERADA") return 1;
   return 0;
}

//==================================================================
// 4) Score de relevância (para sorting — reproduz Python):
//    strength*10 + retests*2 − dist_pips/100
//==================================================================
double SMC_ZoneRelevance(const SMC_ZoneRaw &z)
{
   return SMC_StrengthScore(z.strength) * 10.0
        + z.retests * 2.0
        - z.dist_pips / 100.0;
}

//==================================================================
// 5) SMC_CalculateZones
//    Detecta zonas de acumulação (ACUM) / distribuição (DIST).
//
//    Critério (idêntico ao calculate_smart_zones em Python):
//    ┌─────────────────────────────────────────────────────────────┐
//    │  Para cada barra i ∈ [3, N-4]:                              │
//    │    avg_vol = média de volume das 10 barras anteriores       │
//    │    high_vol = vol[i] > 1.3 × avg_vol                        │
//    │    is_bottom = low[i]<low[i-1] ∧ low[i]<low[i+1]            │
//    │                ∧ close[i+1]>close[i] ∧ close[i+2]>close[i+1]│
//    │    is_top    = high[i]>high[i-1] ∧ high[i]>high[i+1]        │
//    │                ∧ close[i+1]<close[i] ∧ close[i+2]<close[i+1]│
//    │    SE (is_bottom ∨ is_top) ∧ high_vol:                      │
//    │       classifica strength pela vol_ratio                    │
//    │       conta retests nas barras futuras                      │
//    │       calcula dist_pips do preço atual                      │
//    │       adiciona ao array                                     │
//    │  Ordena por relevância e retorna top N                      │
//    └─────────────────────────────────────────────────────────────┘
//
//    Convenção de indexação: arrays em MQL5 OnCalculate vêm como
//    séries CRONOLÓGICAS (NÃO séries invertidas), ou seja:
//       time[0]           = barra mais antiga
//       time[rates_total-1] = barra atual (em formação)
//
//    Não chame ArraySetAsSeries antes — este código assume chronológico.
//==================================================================
int SMC_CalculateZones(
   const string      sym,
   const datetime   &time[],
   const double     &open[],
   const double     &high[],
   const double     &low[],
   const double     &close[],
   const long       &tick_volume[],
   const int         rates_total,
   SMC_ZoneRaw      &out_zones[],
   const int         max_zones          = 16,    // v3.1: 8 → 16 (mais zonas vivas)
   const bool        keep_all_lendarias = true   // v3.1: lendárias têm prioridade absoluta
)
{
   ArrayResize(out_zones, 0);
   if(rates_total < 20) return 0;

   const double pip           = SMC_PipSize(sym);
   const double current_price = close[rates_total - 1];

   SMC_ZoneRaw tmp[];

   // Loop principal: range(3, len(bars)-3)
   for(int i = 3; i < rates_total - 3; i++)
   {
      const double h_ = high[i];
      const double l_ = low[i];
      const double c_ = close[i];
      const double v_ = (double)tick_volume[i];

      // Média de volume das 10 barras anteriores (ou menos se i<10)
      double avg_vol = 0.0;
      int    avg_cnt = 0;
      int    start   = MathMax(0, i - 10);
      for(int j = start; j < i; j++)
      {
         avg_vol += (double)tick_volume[j];
         avg_cnt++;
      }
      if(avg_cnt > 0) avg_vol /= avg_cnt;
      else            avg_vol  = v_;

      bool is_high_volume = (v_ > avg_vol * 1.3);

      const double prev_l  = low[i - 1];
      const double prev_h  = high[i - 1];
      const double next1_l = low[i + 1];
      const double next1_h = high[i + 1];
      const double next1_c = close[i + 1];
      const double next2_c = close[i + 2];

      bool is_bottom = (l_ < prev_l && l_ < next1_l &&
                        next1_c > c_ && next2_c > next1_c);
      bool is_top    = (h_ > prev_h && h_ > next1_h &&
                        next1_c < c_ && next2_c < next1_c);

      if(!((is_bottom || is_top) && is_high_volume)) continue;

      const double zone_price = is_bottom ? l_ : h_;
      const string ztype      = is_bottom ? "ACUM" : "DIST";
      const double vol_ratio  = v_ / MathMax(avg_vol, 1.0);
      const string strength   = SMC_ZoneStrength(vol_ratio);

      // ── v3.1: RETESTS REAIS via state-machine (AWAY → near) ──
      //
      // O contador antigo somava CADA barra dentro do raio touch — inflava
      // o número quando o preço hesitava na zona, e dava 0 quando a zona
      // estava distante. O novo conta apenas TRANSIÇÕES "preço se afastou
      // → preço voltou a tocar".
      //
      // Estado:
      //   away=false  → preço está dentro do raio de touch (ou inicial,
      //                 a barra-pivot define a zona)
      //   away=true   → preço saiu além do raio departure (≥2× touch)
      // Transição away=true → near = +1 retest, com cooldown de 3 barras
      // p/ não duplicar em ruído de wick.
      int retests = 0;
      const double touch     = 15.0 * pip;     // raio "tocou a zona"
      const double departure = 30.0 * pip;     // raio "afastou da zona"
      const int    cooldown  = 3;              // barras mínimas entre retests
      bool   away       = false;
      int    last_touch = i;
      for(int k = i + 1; k < rates_total; k++)
      {
         const double bl = low[k];
         const double bh = high[k];
         // near: candle CRUZA o nível dentro do raio touch
         const bool near_zone = (bl <= zone_price + touch) && (bh >= zone_price - touch);
         // far: candle inteiro fora do raio departure
         const bool far_zone  = (bl > zone_price + departure) || (bh < zone_price - departure);

         if(!away)
         {
            if(far_zone) away = true;
         }
         else
         {
            if(near_zone && (k - last_touch) >= cooldown)
            {
               retests++;
               away = false;
               last_touch = k;
            }
         }
      }

      const double dist_pips = MathAbs(current_price - zone_price) / pip;

      // Anexa ao array temporário
      // ID = zona_tipo + timestamp (estável entre recargas, independe do
      // índice de barra que pode variar quando o MT5 recarrega histórico).
      int n = ArraySize(tmp);
      ArrayResize(tmp, n + 1);
      tmp[n].id         = StringFormat("Z_%s_%I64d", ztype, (long)time[i]);
      tmp[n].price      = NormalizeDouble(zone_price, _Digits);
      tmp[n].zone_type  = ztype;
      tmp[n].strength   = strength;
      tmp[n].retests    = retests;
      tmp[n].vol_ratio  = NormalizeDouble(vol_ratio, 2);
      tmp[n].dist_pips  = NormalizeDouble(dist_pips, 1);
      tmp[n].bar_index  = i;
      tmp[n].bar_time   = time[i];
   }

   // Ordena por relevância decrescente (bubble sort — N tipicamente < 50)
   const int n_tmp = ArraySize(tmp);
   for(int a = 0; a < n_tmp - 1; a++)
   {
      for(int b = 0; b < n_tmp - 1 - a; b++)
      {
         if(SMC_ZoneRelevance(tmp[b]) < SMC_ZoneRelevance(tmp[b + 1]))
         {
            SMC_ZoneRaw swap = tmp[b];
            tmp[b]     = tmp[b + 1];
            tmp[b + 1] = swap;
         }
      }
   }

   // ── v3.1: PRESERVAÇÃO DE LENDÁRIAS ──
   // Antes: top max_zones por relevância — uma EXTREMA com 10 retestes
   // (score 50) podia derrubar uma LENDÁRIA com 0 retestes a 200 pips
   // (score 38). Resultado: regiões antigas perdiam suas lendárias.
   //
   // Agora: se keep_all_lendarias=true, TODAS as LENDÁRIAS entram primeiro
   // (até max_zones), depois o restante das vagas é preenchido por outras
   // forças por relevância. Cap final ainda é max_zones — defesa contra
   // explosão de objetos no chart.
   if(keep_all_lendarias)
   {
      SMC_ZoneRaw lend_arr[], oth_arr[];
      int n_lend = 0, n_oth = 0;
      for(int idx = 0; idx < n_tmp; idx++)
      {
         if(tmp[idx].strength == "LENDARIA")
         {
            ArrayResize(lend_arr, n_lend + 1);
            lend_arr[n_lend++] = tmp[idx];
         }
         else
         {
            ArrayResize(oth_arr, n_oth + 1);
            oth_arr[n_oth++] = tmp[idx];
         }
      }
      const int take_lend = MathMin(n_lend, max_zones);
      const int take_oth  = MathMin(n_oth,  max_zones - take_lend);
      const int total     = take_lend + take_oth;
      ArrayResize(out_zones, total);
      for(int x = 0; x < take_lend; x++) out_zones[x]              = lend_arr[x];
      for(int x = 0; x < take_oth;  x++) out_zones[take_lend + x] = oth_arr[x];
      return total;
   }

   // Mantém top N (modo legado)
   const int keep = MathMin(n_tmp, max_zones);
   ArrayResize(out_zones, keep);
   for(int i = 0; i < keep; i++) out_zones[i] = tmp[i];
   return keep;
}

//==================================================================
// 6) SMC_CalculateAbsorptions
//    Detecta barras de absorção institucional:
//       volume ≥ 2× média AND range ≤ 15 pips
//    Limita-se às últimas `lookback_bars` barras (absorções antigas
//    não têm valor preditivo em Swing).
//==================================================================
int SMC_CalculateAbsorptions(
   const string      sym,
   const datetime   &time[],
   const double     &open[],
   const double     &high[],
   const double     &low[],
   const double     &close[],
   const long       &tick_volume[],
   const int         rates_total,
   SMC_Absorption   &out[],
   const int         lookback_bars = 30
)
{
   ArrayResize(out, 0);
   if(rates_total < 10) return 0;

   const double pip = SMC_PipSize(sym);
   const int    start_loop = MathMax(5, rates_total - lookback_bars);

   for(int i = start_loop; i < rates_total; i++)
   {
      const double o_ = open[i];
      const double h_ = high[i];
      const double l_ = low[i];
      const double c_ = close[i];
      const double v_ = (double)tick_volume[i];

      // média de volume das 10 anteriores
      double avg_vol = 0.0;
      int    cnt = 0;
      for(int j = MathMax(0, i - 10); j < i; j++)
      {
         avg_vol += (double)tick_volume[j];
         cnt++;
      }
      if(cnt == 0) continue;
      avg_vol /= cnt;

      const double range_pips = (h_ - l_) / pip;
      const bool is_high_vol  = (v_ > avg_vol * 2.0);
      const bool is_small_rng = (range_pips < 15.0);

      if(!(is_high_vol && is_small_rng)) continue;

      int n = ArraySize(out);
      ArrayResize(out, n + 1);
      out[n].bar_index  = i;
      out[n].bar_time   = time[i];
      out[n].price      = c_;
      out[n].direction  = (c_ > o_) ? "COMPRA" : "VENDA";
      out[n].vol_ratio  = NormalizeDouble(v_ / MathMax(avg_vol, 1.0), 1);
      out[n].range_pips = NormalizeDouble(range_pips, 1);
   }

   return ArraySize(out);
}

#endif // __SMC_ZONES_MQH__

//+------------------------------------------------------------------+
//|                                          SessionVolumeProfile.mq5 |
//|                       Volume at price, split by trading session   |
//|                                                                  |
//|  Builds a volume profile for the Asia, London and New York        |
//|  sessions separately and draws each one inside its own session.   |
//|                                                                  |
//|  Volume is read per bar and spread across the price bins that the |
//|  bar's high to low range covers, in proportion to the overlap.    |
//|  Individual ticks are never read. A closed session is rebuilt on   |
//|  each new bar from its own finished bars, so it always comes out   |
//|  the same and never changes on screen.                            |
//+------------------------------------------------------------------+
#property copyright "Samir Arman"
#property link      "https://samirarman1333-spec.github.io/samirarman-site/"
#property version   "1.00"
#property description "Volume at price, built separately for the Asia, London and New York sessions and drawn on the chart."
#property indicator_chart_window
#property indicator_buffers 1
#property indicator_plots   1
#property indicator_type1   DRAW_NONE

//--- inputs
enum ENUM_SVP_TIMEBASE
{
   SVP_GMT    = 0,   // Session hours are GMT
   SVP_SERVER = 1    // Session hours are broker server time
};

enum ENUM_SVP_DST
{
   SVP_DST_US   = 0, // Server follows US daylight saving
   SVP_DST_EU   = 1, // Server follows EU daylight saving
   SVP_DST_NONE = 2  // Server has no daylight saving
};

enum ENUM_SVP_VOL
{
   SVP_TICK = 0,     // Tick volume
   SVP_REAL = 1      // Real volume
};

input ENUM_SVP_TIMEBASE InpTimeBase       = SVP_GMT;      // Session hours are
input int              InpServerOffset    = 99;           // Winter offset in hours from GMT, 99 = detect it
input ENUM_SVP_DST     InpDstRule         = SVP_DST_EU;   // Server daylight saving rule
input ENUM_SVP_VOL     InpVolumeType      = SVP_TICK;     // Volume to use

input bool             InpAsiaOn          = true;         // Draw Asia
input int              InpAsiaStart       = 0;            // Asia start hour, 0-23
input int              InpAsiaEnd         = 8;            // Asia end hour, 0-23
input color            InpAsiaColor       = clrSteelBlue; // Asia colour

input bool             InpLondonOn        = true;         // Draw London
input int              InpLondonStart     = 7;            // London start hour, 0-23
input int              InpLondonEnd       = 16;           // London end hour, 0-23
input color            InpLondonColor     = clrGoldenrod; // London colour

input bool             InpNewYorkOn       = true;         // Draw New York
input int              InpNewYorkStart    = 12;           // New York start hour, 0-23
input int              InpNewYorkEnd      = 21;           // New York end hour, 0-23
input color            InpNewYorkColor    = clrFireBrick; // New York colour

input int              InpBins            = 40;           // Price bins per session
input int              InpMaxWidthBars    = 25;           // Widest bar of the profile, in chart bars
input int              InpDaysToShow      = 3;            // How many days back to draw
input bool             InpDrawLiveSession = false;        // Draw the session still running
input bool             InpShowPOC         = true;         // Mark the highest volume price of each session
input bool             InpShowLabels      = true;         // Print the session name and volume
input int              InpLabelFontSize   = 8;            // Label font size

//--- an empty buffer, present because an indicator must have one; it draws nothing
double ExtNothing[];

//--- session instances
int      g_instKey[];
int      g_instSess[];
datetime g_instStart[];
datetime g_instEnd[];
double   g_instLow[];
double   g_instHigh[];
double   g_instVol[];
int      g_instCount = 0;

//--- bins, flat array: instance * bins + bin
double   g_binLow[];
double   g_binHigh[];
double   g_binVol[];

//--- rebuild state
datetime g_lastBar   = 0;
int      g_lastRates = 0;
uint     g_lastTick  = 0;
bool     g_tfWarned  = false;
bool     g_volWarned = false;
int      g_winterOffset = 2;
bool     g_offsetReady  = false;

//+------------------------------------------------------------------+
//| Initialisation                                                   |
//+------------------------------------------------------------------+
int OnInit()
{
   SetIndexBuffer(0, ExtNothing, INDICATOR_DATA);
   PlotIndexSetDouble(0, PLOT_EMPTY_VALUE, EMPTY_VALUE);
   PlotIndexSetString(0, PLOT_LABEL, "SessionVolumeProfile");
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| Clean up                                                         |
//| Runs on every reason: remove, chart change, timeframe change,     |
//| parameters, template, recompile, chart close. Nothing of ours     |
//| is left on the chart.                                            |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   ObjectsDeleteAll(0, "SVP_");
   ChartRedraw();
}

//+------------------------------------------------------------------+
//| Time helpers                                                     |
//+------------------------------------------------------------------+
datetime MakeTime(const int y, const int m, const int d)
{
   MqlDateTime t;
   t.year        = y;
   t.mon         = m;
   t.day         = d;
   t.hour        = 0;
   t.min         = 0;
   t.sec         = 0;
   t.day_of_week = 0;
   t.day_of_year = 0;
   return StructToTime(t);
}

int DowOf(const int y, const int m, const int d)
{
   MqlDateTime o;
   TimeToStruct(MakeTime(y, m, d), o);
   return o.day_of_week;
}

int DaysInMonth(const int y, const int m)
{
   int ny = y;
   int nm = m + 1;
   if(nm > 12)
   {
      nm = 1;
      ny = y + 1;
   }
   return (int)((MakeTime(ny, nm, 1) - MakeTime(y, m, 1)) / 86400);
}

datetime NthSunday(const int y, const int m, const int n)
{
   int dow1  = DowOf(y, m, 1);
   int first = 1 + ((7 - dow1) % 7);
   int day   = first + (n - 1) * 7;
   return MakeTime(y, m, day);
}

datetime LastSunday(const int y, const int m)
{
   int dim = DaysInMonth(y, m);
   int dow = DowOf(y, m, dim);
   return MakeTime(y, m, dim - dow);
}

bool InUsDst(const datetime gmt)
{
   MqlDateTime t;
   TimeToStruct(gmt, t);
   long s = (long)NthSunday(t.year, 3, 2)  + 7 * 3600;   // 02:00 EST is 07:00 UTC
   long e = (long)NthSunday(t.year, 11, 1) + 6 * 3600;   // 02:00 EDT is 06:00 UTC
   return ((long)gmt >= s && (long)gmt < e);
}

bool InEuDst(const datetime gmt)
{
   MqlDateTime t;
   TimeToStruct(gmt, t);
   long s = (long)LastSunday(t.year, 3)  + 3600;         // 01:00 UTC
   long e = (long)LastSunday(t.year, 10) + 3600;
   return ((long)gmt >= s && (long)gmt < e);
}

//--- seconds that must be subtracted from server time to get GMT
int ServerOffsetSeconds(const datetime serverTime)
{
   if(InpTimeBase == SVP_SERVER) return 0;
   int winter = g_winterOffset * 3600;
   datetime approxGmt = (datetime)((long)serverTime - winter);
   bool dst = false;
   if(InpDstRule == SVP_DST_US)      dst = InUsDst(approxGmt);
   else if(InpDstRule == SVP_DST_EU) dst = InEuDst(approxGmt);
   return winter + (dst ? 3600 : 0);
}

//+------------------------------------------------------------------+
//| Session definition helpers                                       |
//+------------------------------------------------------------------+
bool SessionOn(const int s)
{
   if(s == 0) return InpAsiaOn;
   if(s == 1) return InpLondonOn;
   return InpNewYorkOn;
}

int SessionStartMin(const int s)
{
   int h = InpAsiaStart;
   if(s == 1) h = InpLondonStart;
   if(s == 2) h = InpNewYorkStart;
   if(h < 0)  h = 0;
   if(h > 23) h = 23;
   return h * 60;
}

int SessionEndMin(const int s)
{
   int h = InpAsiaEnd;
   if(s == 1) h = InpLondonEnd;
   if(s == 2) h = InpNewYorkEnd;
   if(h < 0)  h = 0;
   if(h > 23) h = 23;
   return h * 60;
}

color SessionColor(const int s)
{
   if(s == 0) return InpAsiaColor;
   if(s == 1) return InpLondonColor;
   return InpNewYorkColor;
}

string SessionName(const int s)
{
   if(s == 0) return "Asia";
   if(s == 1) return "London";
   return "New York";
}

//--- true when the minute of day is inside the session window
bool InWindow(const int minuteOfDay, const int s)
{
   int a = SessionStartMin(s);
   int b = SessionEndMin(s);
   if(a == b) return false;
   if(a < b)  return (minuteOfDay >= a && minuteOfDay < b);
   return (minuteOfDay >= a || minuteOfDay < b);   // window crosses midnight
}

//+------------------------------------------------------------------+
//| Create one session instance                                      |
//+------------------------------------------------------------------+
int CreateInstance(const int s, const int dayIndex, const datetime barTime)
{
   if(g_instCount >= 500) return -1;

   g_instCount++;
   ArrayResize(g_instKey,   g_instCount);
   ArrayResize(g_instSess,  g_instCount);
   ArrayResize(g_instStart, g_instCount);
   ArrayResize(g_instEnd,   g_instCount);
   ArrayResize(g_instLow,   g_instCount);
   ArrayResize(g_instHigh,  g_instCount);
   ArrayResize(g_instVol,   g_instCount);

   int i = g_instCount - 1;
   g_instKey[i]   = s * 1000000 + dayIndex;
   g_instSess[i]  = s;
   g_instStart[i] = barTime;
   g_instEnd[i]   = barTime;
   g_instLow[i]   = 0.0;
   g_instHigh[i]  = 0.0;
   g_instVol[i]   = 0.0;
   return i;
}

//+------------------------------------------------------------------+
//| Work out the broker's winter offset in GMT                       |
//|                                                                  |
//| TimeCurrent is the server clock, TimeGMT is real GMT, so their    |
//| difference is the offset in force right now. If the server is     |
//| currently inside daylight saving by the chosen rule, the winter   |
//| offset is one hour less than that.                                |
//+------------------------------------------------------------------+
void ResolveOffset()
{
   if(InpServerOffset >= -12 && InpServerOffset <= 14)
   {
      g_winterOffset = InpServerOffset;
      g_offsetReady  = true;
      string sg = "";
      if(g_winterOffset >= 0) sg = "+";
      Print("Session Volume Profile: winter offset set by input, GMT", sg, g_winterOffset, ".");
      return;
   }

   long tc = (long)TimeCurrent();
   if(tc <= 0) return;                     // no server time yet, try again on the next call

   long tg  = (long)TimeGMT();
   long cur = tc - tg;

   if(tg <= 0 || cur == 0 || cur < -14 * 3600 || cur > 14 * 3600)
   {
      g_winterOffset = 2;
      g_offsetReady  = true;
      Print("Session Volume Profile: could not detect the server offset, using winter GMT+2. If the profiles start an hour early or late, set InpServerOffset by hand.");
      return;
   }

   datetime gmtNow = (datetime)tg;
   bool dstNow = false;
   if(InpDstRule == SVP_DST_US)      dstNow = InUsDst(gmtNow);
   else if(InpDstRule == SVP_DST_EU) dstNow = InEuDst(gmtNow);

   long winter = cur;
   if(dstNow) winter -= 3600;

   g_winterOffset = (int)MathRound((double)winter / 3600.0);

   string sgCur = "";
   if(cur >= 0) sgCur = "+";
   string sgWin = "";
   if(g_winterOffset >= 0) sgWin = "+";

   string dstTxt = ", no daylight saving in force";
   if(dstNow) dstTxt = ", daylight saving in force";

   Print("Session Volume Profile: server clock is GMT", sgCur, DoubleToString((double)cur / 3600.0, 2),
         dstTxt, ", so the winter offset is GMT", sgWin, g_winterOffset,
         ". Set InpServerOffset to override.");

   if(g_winterOffset < -12 || g_winterOffset > 14)
   {
      g_winterOffset = 2;
      Print("Session Volume Profile: the detected offset looks wrong, using winter GMT+2 instead.");
   }
   g_offsetReady = true;
}

//+------------------------------------------------------------------+
//| The moment a session is scheduled to close, in server time       |
//+------------------------------------------------------------------+
datetime ScheduledClose(const int k)
{
   int s        = g_instSess[k];
   int dayIndex = g_instKey[k] % 1000000;

   long gmtClose = (long)dayIndex * 86400 + (long)SessionEndMin(s) * 60;
   if(SessionStartMin(s) > SessionEndMin(s))
      gmtClose += 86400;                        // the window crosses midnight

   datetime guessServer = (datetime)(gmtClose + (long)g_winterOffset * 3600);
   int off = ServerOffsetSeconds(guessServer);
   return (datetime)(gmtClose + off);
}

//+------------------------------------------------------------------+
//| Draw one session instance                                        |
//+------------------------------------------------------------------+
void DrawInstance(const int idx, const int bins, const int barSeconds)
{
   if(idx < 0 || idx >= g_instCount) return;
   if(g_instHigh[idx] <= g_instLow[idx]) return;
   if(g_instVol[idx] <= 0.0) return;

   int s = g_instSess[idx];
   string tag = SessionName(s);
   StringReplace(tag, " ", "");
   string prefix = StringFormat("SVP_%s_%d_", tag, g_instKey[idx]);

   double span    = g_instHigh[idx] - g_instLow[idx];
   double binSize = span / (double)bins;
   if(binSize <= 0.0) return;

   double maxBin = 0.0;
   int    pocBin = -1;
   for(int b = 0; b < bins; b++)
   {
      double v = g_binVol[idx * bins + b];
      if(v > maxBin)
      {
         maxBin = v;
         pocBin = b;
      }
   }
   if(maxBin <= 0.0) return;

   datetime sessStart = g_instStart[idx];
   datetime sessEnd   = (datetime)((long)g_instEnd[idx] + barSeconds);
   int      sessSecs  = (int)((long)sessEnd - (long)sessStart);
   if(sessSecs <= 0) return;

   int maxSecs = InpMaxWidthBars * barSeconds;
   if(maxSecs > sessSecs)  maxSecs = sessSecs;
   if(maxSecs < barSeconds) maxSecs = barSeconds;

   for(int b = 0; b < bins; b++)
   {
      double v = g_binVol[idx * bins + b];
      if(v <= 0.0) continue;

      int w = (int)((double)maxSecs * (v / maxBin));
      if(w < barSeconds) w = barSeconds;
      if(w > maxSecs)    w = maxSecs;

      datetime x2 = sessEnd;
      datetime x1 = (datetime)((long)x2 - w);
      double   y1 = g_binLow[idx * bins + b];
      double   y2 = g_binHigh[idx * bins + b];

      string name = prefix + IntegerToString(b);
      if(ObjectFind(0, name) < 0)
         ObjectCreate(0, name, OBJ_RECTANGLE, 0, x1, y1, x2, y2);
      else
      {
         ObjectMove(0, name, 0, x1, y1);
         ObjectMove(0, name, 1, x2, y2);
      }
      ObjectSetInteger(0, name, OBJPROP_COLOR, SessionColor(s));
      ObjectSetInteger(0, name, OBJPROP_FILL, true);
      ObjectSetInteger(0, name, OBJPROP_BACK, true);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_SELECTED, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, 1);
   }

   if(InpShowPOC && pocBin >= 0)
   {
      string pname  = prefix + "POC";
      double pprice = (g_binLow[idx * bins + pocBin] + g_binHigh[idx * bins + pocBin]) / 2.0;
      if(ObjectFind(0, pname) < 0)
         ObjectCreate(0, pname, OBJ_TREND, 0, sessStart, pprice, sessEnd, pprice);
      else
      {
         ObjectMove(0, pname, 0, sessStart, pprice);
         ObjectMove(0, pname, 1, sessEnd, pprice);
      }
      ObjectSetInteger(0, pname, OBJPROP_COLOR, SessionColor(s));
      ObjectSetInteger(0, pname, OBJPROP_STYLE, STYLE_DOT);
      ObjectSetInteger(0, pname, OBJPROP_WIDTH, 1);
      ObjectSetInteger(0, pname, OBJPROP_RAY_RIGHT, false);
      ObjectSetInteger(0, pname, OBJPROP_BACK, true);
      ObjectSetInteger(0, pname, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, pname, OBJPROP_HIDDEN, true);
   }

   if(InpShowLabels)
   {
      string lname = prefix + "LBL";
      string text  = StringFormat("%s  volume %s", SessionName(s), DoubleToString(g_instVol[idx], 0));
      double ly    = g_instHigh[idx];
      if(ObjectFind(0, lname) < 0)
         ObjectCreate(0, lname, OBJ_TEXT, 0, sessStart, ly);
      else
         ObjectMove(0, lname, 0, sessStart, ly);
      ObjectSetString(0, lname, OBJPROP_TEXT, text);
      ObjectSetInteger(0, lname, OBJPROP_COLOR, SessionColor(s));
      ObjectSetInteger(0, lname, OBJPROP_FONTSIZE, InpLabelFontSize);
      ObjectSetInteger(0, lname, OBJPROP_ANCHOR, ANCHOR_LEFT_LOWER);
      ObjectSetInteger(0, lname, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, lname, OBJPROP_HIDDEN, true);
   }
}

//+------------------------------------------------------------------+
//| Custom indicator calculation                                     |
//+------------------------------------------------------------------+
int OnCalculate(const int rates_total,
                const int prev_calculated,
                const datetime &time[],
                const double &open[],
                const double &high[],
                const double &low[],
                const double &close[],
                const long &tick_volume[],
                const long &volume[],
                const int &spread[])
{
   if(rates_total < 10) return 0;

   datetime lastBar = time[rates_total - 1];
   bool unchanged = (prev_calculated == rates_total && lastBar == g_lastBar && rates_total == g_lastRates);
   if(unchanged)
   {
      // nothing new to draw unless the session still running is being shown
      if(!InpDrawLiveSession) return rates_total;
      uint nowTick = GetTickCount();
      if((nowTick - g_lastTick) < 5000) return rates_total;
   }
   g_lastTick = GetTickCount();

   int barSeconds = PeriodSeconds();
   if(barSeconds <= 0) barSeconds = 60;

   // H4 and above hold too few bars per session for a profile to mean anything
   if(barSeconds > 3600)
   {
      ObjectsDeleteAll(0, "SVP_");
      ChartRedraw();
      if(!g_tfWarned)
      {
         Print("Session Volume Profile is built for M1 to H1. On H4 and above a session holds too few bars to profile, so nothing is drawn.");
         g_tfWarned = true;
      }
      g_lastBar   = lastBar;
      g_lastRates = rates_total;
      return rates_total;
   }

   if(!g_offsetReady) ResolveOffset();

   // the plot buffer draws nothing; fill only what is new
   int fromBar = prev_calculated - 1;
   if(fromBar < 0) fromBar = 0;
   for(int i = fromBar; i < rates_total; i++)
      ExtNothing[i] = EMPTY_VALUE;

   g_lastBar   = lastBar;
   g_lastRates = rates_total;

   int bins = InpBins;
   if(bins < 5)   bins = 5;
   if(bins > 200) bins = 200;

   //--- only the window we draw, plus one day of margin
   int startBar = 0;
   long oldest = (long)lastBar - (long)(InpDaysToShow + 1) * 86400;
   for(int i = rates_total - 1; i >= 0; i--)
   {
      if((long)time[i] < oldest)
      {
         startBar = i + 1;
         break;
      }
   }
   if(startBar < 0) startBar = 0;

   //--- pass one: find the session instances
   ArrayResize(g_instKey, 0);
   ArrayResize(g_instSess, 0);
   ArrayResize(g_instStart, 0);
   ArrayResize(g_instEnd, 0);
   ArrayResize(g_instLow, 0);
   ArrayResize(g_instHigh, 0);
   ArrayResize(g_instVol, 0);
   g_instCount = 0;

   int lastInst[3];
   lastInst[0] = -1;
   lastInst[1] = -1;
   lastInst[2] = -1;

   for(int i = startBar; i < rates_total; i++)
   {
      datetime gmt = (datetime)((long)time[i] - ServerOffsetSeconds(time[i]));
      MqlDateTime st;
      TimeToStruct(gmt, st);
      int minuteOfDay = st.hour * 60 + st.min;
      int dayIndex    = (int)((long)gmt / 86400);

      for(int s = 0; s < 3; s++)
      {
         if(!SessionOn(s)) continue;
         if(!InWindow(minuteOfDay, s)) continue;

         int di = dayIndex;
         if(SessionStartMin(s) > SessionEndMin(s) && minuteOfDay < SessionEndMin(s))
            di = dayIndex - 1;

         int key = s * 1000000 + di;
         int idx = lastInst[s];
         if(idx < 0 || g_instKey[idx] != key)
         {
            idx = CreateInstance(s, di, time[i]);
            lastInst[s] = idx;
         }
         if(idx < 0) continue;

         g_instEnd[idx] = time[i];
         if(g_instLow[idx] == 0.0 && g_instHigh[idx] == 0.0)
         {
            g_instLow[idx]  = low[i];
            g_instHigh[idx] = high[i];
         }
         else
         {
            if(low[i]  < g_instLow[idx])  g_instLow[idx]  = low[i];
            if(high[i] > g_instHigh[idx]) g_instHigh[idx] = high[i];
         }
      }
   }

   if(g_instCount <= 0)
   {
      ObjectsDeleteAll(0, "SVP_");
      ChartRedraw();
      return rates_total;
   }

   //--- bins
   ArrayResize(g_binLow,  g_instCount * bins);
   ArrayResize(g_binHigh, g_instCount * bins);
   ArrayResize(g_binVol,  g_instCount * bins);
   ArrayInitialize(g_binVol, 0.0);

   for(int k = 0; k < g_instCount; k++)
   {
      double lo   = g_instLow[k];
      double hi   = g_instHigh[k];
      double step = (hi - lo) / (double)bins;
      if(step <= 0.0) step = 0.0000001;
      for(int b = 0; b < bins; b++)
      {
         g_binLow[k * bins + b]  = lo + step * b;
         g_binHigh[k * bins + b] = lo + step * (b + 1);
      }
   }

   //--- pass two: put volume into the bins
   int cur[3];
   cur[0] = -1;
   cur[1] = -1;
   cur[2] = -1;

   for(int i = startBar; i < rates_total; i++)
   {
      datetime gmt = (datetime)((long)time[i] - ServerOffsetSeconds(time[i]));
      MqlDateTime st;
      TimeToStruct(gmt, st);
      int minuteOfDay = st.hour * 60 + st.min;
      int dayIndex    = (int)((long)gmt / 86400);

      double v = 0.0;
      if(InpVolumeType == SVP_REAL)
      {
         v = (double)volume[i];
         if(v <= 0.0 && tick_volume[i] > 0)
         {
            // most spot forex symbols report no real volume at all
            v = (double)tick_volume[i];
            if(!g_volWarned)
            {
               Print("This symbol reports no real volume. Tick volume is used instead.");
               g_volWarned = true;
            }
         }
      }
      else
      {
         v = (double)tick_volume[i];
      }
      if(v <= 0.0) continue;

      for(int s = 0; s < 3; s++)
      {
         if(!SessionOn(s)) continue;
         if(!InWindow(minuteOfDay, s)) continue;

         int di = dayIndex;
         if(SessionStartMin(s) > SessionEndMin(s) && minuteOfDay < SessionEndMin(s))
            di = dayIndex - 1;
         int key = s * 1000000 + di;

         if(cur[s] < 0 || g_instKey[cur[s]] != key)
         {
            cur[s] = -1;
            for(int k = 0; k < g_instCount; k++)
            {
               if(g_instKey[k] != key) continue;
               if((long)time[i] < (long)g_instStart[k]) continue;
               if((long)time[i] > (long)g_instEnd[k]) continue;
               cur[s] = k;
               break;
            }
         }
         if(cur[s] < 0) continue;

         int k = cur[s];
         g_instVol[k] += v;

         double lo   = g_instLow[k];
         double hi   = g_instHigh[k];
         double span = hi - lo;
         double step = span / (double)bins;

         double bLow  = low[i];
         double bHigh = high[i];

         if(span <= 0.0 || bHigh <= bLow)
         {
            int b0 = 0;
            if(step > 0.0)
            {
               b0 = (int)((bLow - lo) / step);
               if(b0 < 0) b0 = 0;
               if(b0 >= bins) b0 = bins - 1;
            }
            g_binVol[k * bins + b0] += v;
            continue;
         }

         double totalOverlap = 0.0;
         for(int b = 0; b < bins; b++)
         {
            double bl = g_binLow[k * bins + b];
            double bh = g_binHigh[k * bins + b];
            double ov = MathMin(bh, bHigh) - MathMax(bl, bLow);
            if(ov > 0.0) totalOverlap += ov;
         }

         if(totalOverlap <= 0.0)
         {
            int b0 = (int)((bLow - lo) / step);
            if(b0 < 0) b0 = 0;
            if(b0 >= bins) b0 = bins - 1;
            g_binVol[k * bins + b0] += v;
            continue;
         }

         for(int b = 0; b < bins; b++)
         {
            double bl = g_binLow[k * bins + b];
            double bh = g_binHigh[k * bins + b];
            double ov = MathMin(bh, bHigh) - MathMax(bl, bLow);
            if(ov > 0.0)
               g_binVol[k * bins + b] += v * (ov / totalOverlap);
         }
      }
   }

   //--- draw the sessions we want
   ObjectsDeleteAll(0, "SVP_");
   for(int k = 0; k < g_instCount; k++)
   {
      bool closed = ((long)lastBar >= (long)ScheduledClose(k));
      if(!closed && !InpDrawLiveSession) continue;
      if(closed && ((long)lastBar - (long)g_instEnd[k]) > (long)InpDaysToShow * 86400) continue;
      DrawInstance(k, bins, barSeconds);
   }

   ChartRedraw();
   return rates_total;
}
//+------------------------------------------------------------------+

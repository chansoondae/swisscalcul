# Swiss Travel Pass Calculator — Minimal Working Sample (Next.js App Router, TypeScript)

> 단일 리포 안에서 바로 붙여 넣어 동작 가능한 **최소 구현**입니다. `types`, `ontology`, `pricing/DP`, `server action`, `container`, `presentational` 구성으로 나눴습니다.
>
> **테스트 방법(요지)**: 아래 파일들을 동일한 프로젝트에 생성 → `npm run dev` → `/demo` 경로 접속.

---

## 📁 File Tree

```
app/
  demo/
    page.tsx
  api/
    recommend/route.ts
  actions/
    recommend.ts
components/
  containers/
    ItineraryContainer.tsx
  presentational/
    DayCostRow.tsx
    RecommendationCard.tsx
lib/
  types.ts
  ontology.ts
  pricing.ts
  dp.ts
  mockData.ts
```

> **주의:** 실제 노선/가격 데이터는 간소화했습니다. 구조와 흐름을 확인하기 위한 샘플로, 실 데이터는 동일 스키마로 교체하세요.

---

## lib/types.ts

```ts
// 기본 타입 정의 — 일정·구간·패스·규칙
export type StationId = string;
export type PassKind = "STP_CONSEC" | "STP_FLEX" | "SAVER_DAY" | "JUNGFRAU_VIP";

export interface RouteFact {
  from: StationId; to: StationId;
  price2: number; // 2등석
  price1: number; // 1등석
  durationMin: number;
  via?: StationId[];
  transfers: number;
}

export interface AttractionFact {
  id: string; name: string; base: StationId;
  priceRegular: number; priceSTP?: number; priceSaver?: number; priceJVIP?: number;
  transport: "Train" | "CableCar" | "Funicular" | "Ferry";
  region?: string; // e.g. "JUNGFRAU"
}

export interface PassPrice {
  kind: PassKind; durationDays?: number; class: "1st" | "2nd";
  priceAdult: number; validityDays?: number; // FLEX 전용
}

export interface PassRule {
  appliesTo: { routeIds?: string[]; region?: string; transport?: string };
  discount?: { type: "percent" | "fixed"; value: number };
  exclusions?: string[];
}

export interface DayPlan {
  date: string; // YYYY-MM-DD
  in: StationId; // 시작역(혹은 숙소/공항)
  activities: { attractionId?: string; label?: string }[]; // 베이스역 자동보정
  out: StationId; // 종료역(숙소/다음날 In)
}

export interface ItineraryInput {
  clazz: "2nd" | "1st";
  days: DayPlan[];
}

export interface DayCost {
  date: string;
  regular: number; // STP/세이버/지역패스 적용 전 전체 합계
  withSTP: number; // STP 가정 시(교통 0, 액티비티 STP가) 비용
  withSaverBase: number; // 세이버 베이스(하루권) + 액티비티 세이버가
}

export interface Recommendation {
  label: string; // 예: "STP 4일(7/12~7/15)"
  total: number; // 총 비용
  breakdown: string[]; // 설명 라인들
  badges?: string[]; // "최저가" 등
}

export interface RecommendResponse {
  best: Recommendation;
  alternatives: Recommendation[];
  dayCosts: DayCost[];
}
```

---

## lib/ontology.ts

```ts
// 일정 정규화 및 세그먼트 생성, 룰/인덱스 도우미
import { DayPlan, ItineraryInput, RouteFact, AttractionFact, StationId } from "./types";
import { ROUTES, ATTRACTIONS } from "./mockData";

export type RouteIndex = Record<StationId, Record<StationId, RouteFact>>;
export type AttractionIndex = Record<string, AttractionFact>;

export function buildRouteIndex(routes: RouteFact[]): RouteIndex {
  const idx: RouteIndex = {} as any;
  for (const r of routes) {
    idx[r.from] ??= {} as any;
    idx[r.to] ??= {} as any;
    idx[r.from][r.to] = r;
    // 대칭 보완(간단 샘플: 가격/시간 동일 가정)
    if (!idx[r.to][r.from]) idx[r.to][r.from] = { ...r, from: r.to, to: r.from };
  }
  return idx;
}

export function buildAttractionIndex(atts: AttractionFact[]): AttractionIndex {
  const idx: AttractionIndex = {} as any;
  for (const a of atts) idx[a.id] = a;
  return idx;
}

const ROUTE_IDX = buildRouteIndex(ROUTES);
const ATT_IDX = buildAttractionIndex(ATTRACTIONS);

export interface DaySegments {
  date: string;
  stationSeq: StationId[]; // In -> act.base* -> Out
}

export function normalizeDay(plan: DayPlan): DaySegments {
  const stationSeq: StationId[] = [plan.in];
  for (const act of plan.activities) {
    if (act.attractionId) {
      const a = ATT_IDX[act.attractionId];
      if (a) stationSeq.push(a.base);
    }
  }
  stationSeq.push(plan.out);
  return { date: plan.date, stationSeq };
}

export function dayRegularTransportCost(stationSeq: StationId[], clazz: "1st" | "2nd"): number {
  let sum = 0;
  for (let i = 0; i < stationSeq.length - 1; i++) {
    const a = stationSeq[i], b = stationSeq[i + 1];
    const rf = ROUTE_IDX[a]?.[b];
    if (!rf) throw new Error(`Missing route: ${a} -> ${b}`);
    sum += clazz === "1st" ? rf.price1 : rf.price2;
  }
  return sum;
}

export function dayActivityCost(plan: DayPlan, mode: "regular" | "STP" | "Saver"): number {
  let sum = 0;
  for (const act of plan.activities) {
    if (!act.attractionId) continue;
    const a = ATT_IDX[act.attractionId];
    if (!a) continue;
    if (mode === "regular") sum += a.priceRegular;
    else if (mode === "STP") sum += a.priceSTP ?? a.priceRegular;
    else if (mode === "Saver") sum += a.priceSaver ?? a.priceRegular;
  }
  return sum;
}
```

---

## lib/pricing.ts

```ts
// 가격 테이블과 1일 세이버 베이스, STP 가격표(샘플)
import { PassPrice } from "./types";

export const SAVER_BASE_BY_CLASS = {
  "2nd": 52, // 예시값
  "1st": 88,
} as const;

export const STP_CONSEC_PRICES: PassPrice[] = [
  { kind: "STP_CONSEC", durationDays: 3, class: "2nd", priceAdult: 232 },
  { kind: "STP_CONSEC", durationDays: 4, class: "2nd", priceAdult: 281 },
  { kind: "STP_CONSEC", durationDays: 6, class: "2nd", priceAdult: 359 },
  { kind: "STP_CONSEC", durationDays: 8, class: "2nd", priceAdult: 389 },
  { kind: "STP_CONSEC", durationDays: 15, class: "2nd", priceAdult: 429 },
  // 1등석 샘플(옵션)
  { kind: "STP_CONSEC", durationDays: 4, class: "1st", priceAdult: 447 },
];

export function getSTPPrice(durationDays: number, clazz: "1st"|"2nd"): number | undefined {
  return STP_CONSEC_PRICES.find(p => p.durationDays === durationDays && p.class === clazz)?.priceAdult;
}
```

---

## lib/dp.ts

```ts
// 연속형 STP DP + 세이버/레귤러 비교 유틸
import { DayCost, ItineraryInput, Recommendation } from "./types";
import { normalizeDay, dayRegularTransportCost, dayActivityCost } from "./ontology";
import { SAVER_BASE_BY_CLASS, getSTPPrice } from "./pricing";

export function computeDayCosts(input: ItineraryInput): DayCost[] {
  return input.days.map((plan) => {
    const seg = normalizeDay(plan);
    const transportRegular = dayRegularTransportCost(seg.stationSeq, input.clazz);
    const activityRegular = dayActivityCost(plan, "regular");

    const withSTP = dayActivityCost(plan, "STP"); // 교통 0 가정

    const saverBase = SAVER_BASE_BY_CLASS[input.clazz];
    const withSaverBase = saverBase + dayActivityCost(plan, "Saver");

    return {
      date: plan.date,
      regular: transportRegular + activityRegular,
      withSTP,
      withSaverBase,
    };
  });
}

// Consecutive STP: 시작일과 일수 최적화(간단 DP)
export function optimizeSTPConsecutive(days: DayCost[], clazz: "1st"|"2nd"): Recommendation[] {
  const n = days.length;
  const options = [3,4,6,8,15].filter(k => k <= n);
  const recs: Recommendation[] = [];

  for (const k of options) {
    let bestTotal = Infinity;
    let bestStart = 0;
    const passPrice = getSTPPrice(k, clazz);
    if (!passPrice) continue;
    for (let s=0; s<=n-k; s++) {
      let total = 0;
      for (let i=0;i<n;i++) {
        const inSTP = i>=s && i<s+k;
        total += inSTP ? days[i].withSTP : days[i].regular;
      }
      total += passPrice;
      if (total < bestTotal) { bestTotal = total; bestStart = s; }
    }
    const startDate = days[bestStart].date;
    const endDate = days[bestStart + k - 1].date;
    recs.push({
      label: `STP ${k}일 (${startDate}~${endDate})`,
      total: Math.round(bestTotal),
      breakdown: [
        `패스가: ${passPrice}`,
        `패스 구간(교통 0, 액티비티 STP가) + 비적용일 레귤러 합산`,
      ],
      badges: ["연속형"]
    });
  }
  return recs.sort((a,b)=>a.total-b.total);
}

export function baselineAlternatives(days: DayCost[], clazz: "1st"|"2nd"): Recommendation[] {
  // All Regular
  const allRegular = days.reduce((s,d)=>s+d.regular,0);
  // Per-day Saver if cheaper
  const perDay = days.map(d => Math.min(d.regular, d.withSaverBase));
  const saverMixed = perDay.reduce((s,v)=>s+v,0);

  const recs: Recommendation[] = [
    { label: "모두 일반 요금", total: Math.round(allRegular), breakdown: ["교통+액티비티 전부 일반가"] },
    { label: "하루 단위로 세이버/일반 혼합", total: Math.round(saverMixed), breakdown: ["각 날짜별로 더 싼 쪽 선택"] }
  ];
  return recs.sort((a,b)=>a.total-b.total);
}
```

---

## lib/mockData.ts

```ts
// 극소 샘플 데이터(스키마만 맞춰 동작 확인용)
import { AttractionFact, RouteFact } from "./types";

export const ROUTES: RouteFact[] = [
  { from: "Zurich Flughafen", to: "Luzern", price2: 15, price1: 27, durationMin: 65, transfers: 1 },
  { from: "Luzern", to: "Interlaken Ost", price2: 20, price1: 35, durationMin: 110, transfers: 1 },
  { from: "Interlaken Ost", to: "Grindelwald", price2: 7, price1: 12, durationMin: 30, transfers: 0 },
  { from: "Grindelwald", to: "Interlaken Ost", price2: 7, price1: 12, durationMin: 30, transfers: 0 },
  { from: "Interlaken Ost", to: "Zurich Flughafen", price2: 25, price1: 44, durationMin: 135, transfers: 1 },
];

export const ATTRACTIONS: AttractionFact[] = [
  { id: "first", name: "First", base: "Grindelwald", transport: "CableCar", priceRegular: 68, priceSTP: 51, priceSaver: 68 },
  { id: "jungfraujoch", name: "Jungfraujoch", base: "Grindelwald", transport: "Train", priceRegular: 220, priceSTP: 165, priceSaver: 220 },
  { id: "harder-kulm", name: "Harder Kulm", base: "Interlaken Ost", transport: "Funicular", priceRegular: 34, priceSTP: 25, priceSaver: 34 },
];
```

---

## app/actions/recommend.ts (Server Action)

```ts
"use server";
import { ItineraryInput, RecommendResponse } from "@/lib/types";
import { computeDayCosts, optimizeSTPConsecutive, baselineAlternatives } from "@/lib/dp";

export async function recommendAction(input: ItineraryInput): Promise<RecommendResponse> {
  const dayCosts = computeDayCosts(input);
  const stp = optimizeSTPConsecutive(dayCosts, input.clazz);
  const base = baselineAlternatives(dayCosts, input.clazz);

  const candidates = [...stp, ...base].sort((a,b)=>a.total-b.total);
  return {
    best: candidates[0],
    alternatives: candidates.slice(1, Math.min(5, candidates.length)),
    dayCosts
  };
}
```

---

## app/api/recommend/route.ts (Edge/Node Route — 선택사항)

```ts
import { NextRequest, NextResponse } from "next/server";
import { recommendAction } from "@/app/actions/recommend";

export async function POST(req: NextRequest) {
  const body = await req.json();
  const result = await recommendAction(body);
  return NextResponse.json(result);
}
```

---

## components/presentational/DayCostRow.tsx

```tsx
import React from "react";
import { DayCost } from "@/lib/types";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";

export function DayCostTable({ rows }: { rows: DayCost[] }) {
  return (
    <Table>
      <TableHeader>
        <TableRow>
          <TableHead>Date</TableHead>
          <TableHead className="text-right">Regular</TableHead>
          <TableHead className="text-right">STP</TableHead>
          <TableHead className="text-right">Saver</TableHead>
        </TableRow>
      </TableHeader>
      <TableBody>
        {rows.map((d)=> (
          <TableRow key={d.date}>
            <TableCell className="whitespace-nowrap">{d.date}</TableCell>
            <TableCell className="text-right tabular-nums">CHF {d.regular}</TableCell>
            <TableCell className="text-right tabular-nums">CHF {d.withSTP}</TableCell>
            <TableCell className="text-right tabular-nums">CHF {d.withSaverBase}</TableCell>
          </TableRow>
        ))}
      </TableBody>
    </Table>
  );
}
```

---

## components/presentational/RecommendationCard.tsx

```tsx
import React from "react";
import { Recommendation } from "@/lib/types";
import { Card, CardHeader, CardTitle, CardDescription, CardContent } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";

export default function RecommendationCard({ r, highlight=false }: { r: Recommendation; highlight?: boolean }) {
  return (
    <Card className={highlight ? "ring-2 ring-primary" : ""}>
      <CardHeader className="pb-2">
        <div className="flex items-baseline justify-between">
          <CardTitle className="text-lg">{r.label}</CardTitle>
          <div className="text-2xl font-bold tabular-nums">CHF {r.total}</div>
        </div>
        <CardDescription>입력한 일정 기준 추천 조합</CardDescription>
      </CardHeader>
      <CardContent>
        <ul className="mb-3 list-disc pl-5 text-sm text-muted-foreground">
          {r.breakdown.map((b,i)=>(<li key={i}>{b}</li>))}
        </ul>
        {r.badges && (
          <div className="flex flex-wrap gap-2">
            {r.badges.map((b,i)=>(<Badge key={i} variant={b === "최저가" ? "default" : "secondary"}>{b}</Badge>))}
          </div>
        )}
      </CardContent>
    </Card>
  );
}
```

---

## components/containers/ItineraryContainer.tsx

```tsx
"use client";
import React from "react";
import { useState } from "react";
import { ItineraryInput, DayPlan, RecommendResponse } from "@/lib/types";
import RecommendationCard from "@/components/presentational/RecommendationCard";
import { recommendAction } from "@/app/actions/recommend";
import { Card, CardHeader, CardTitle, CardContent } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { Tabs, TabsList, TabsTrigger, TabsContent } from "@/components/ui/tabs";
import { DayCostTable } from "@/components/presentational/DayCostRow";

export default function ItineraryContainer() {
  const [clazz, setClazz] = useState<"1st"|"2nd">("2nd");
  const [days, setDays] = useState<DayPlan[]>([ // 데모 일정
    { date: "2025-07-10", in: "Zurich Flughafen", activities: [], out: "Luzern" },
    { date: "2025-07-11", in: "Luzern", activities: [{ attractionId: "harder-kulm" }], out: "Interlaken Ost" },
    { date: "2025-07-12", in: "Interlaken Ost", activities: [{ attractionId: "first" }], out: "Grindelwald" },
    { date: "2025-07-13", in: "Grindelwald", activities: [{ attractionId: "jungfraujoch" }], out: "Interlaken Ost" },
    { date: "2025-07-14", in: "Interlaken Ost", activities: [], out: "Zurich Flughafen" },
  ]);
  const [resp, setResp] = useState<RecommendResponse | null>(null);
  const [loading, setLoading] = useState(false);

  const run = async () => {
    setLoading(true);
    try {
      const input: ItineraryInput = { clazz, days };
      const r = await recommendAction(input);
      setResp(r);
    } finally { setLoading(false); }
  };

  return (
    <div className="space-y-6">
      <Card>
        <CardHeader className="pb-3">
          <CardTitle className="text-xl">설정</CardTitle>
        </CardHeader>
        <CardContent className="flex flex-wrap items-center gap-3">
          <div className="flex items-center gap-2">
            <span className="text-sm text-muted-foreground">Class</span>
            <Select value={clazz} onValueChange={(v)=>setClazz(v as any)}>
              <SelectTrigger className="w-36"><SelectValue placeholder="Select" /></SelectTrigger>
              <SelectContent>
                <SelectItem value="2nd">2nd</SelectItem>
                <SelectItem value="1st">1st</SelectItem>
              </SelectContent>
            </Select>
          </div>
          <Button onClick={run} disabled={loading}>
            {loading ? "계산중..." : "추천 계산"}
          </Button>
        </CardContent>
      </Card>

      {resp && (
        <Tabs defaultValue="best" className="w-full">
          <TabsList>
            <TabsTrigger value="best">추천</TabsTrigger>
            <TabsTrigger value="alts">대안</TabsTrigger>
            <TabsTrigger value="breakdown">일자별 비용</TabsTrigger>
          </TabsList>
          <TabsContent value="best" className="mt-4">
            <div className="grid gap-4 md:grid-cols-3">
              <RecommendationCard r={resp.best} highlight />
            </div>
          </TabsContent>
          <TabsContent value="alts" className="mt-4">
            <div className="grid gap-4 md:grid-cols-3">
              {resp.alternatives.map((r,i)=>(<RecommendationCard key={i} r={r} />))}
            </div>
          </TabsContent>
          <TabsContent value="breakdown" className="mt-4">
            <Card>
              <CardHeader className="pb-2"><CardTitle>일자별 비용 비교</CardTitle></CardHeader>
              <CardContent>
                <DayCostTable rows={resp.dayCosts} />
              </CardContent>
            </Card>
          </TabsContent>
        </Tabs>
      )}
    </div>
  );
}
```

---

## app/demo/page.tsx

```tsx
import React from "react";
import ItineraryContainer from "@/components/containers/ItineraryContainer";

export default function Page() {
  return (
    <main className="mx-auto max-w-5xl p-6">
      <h1 className="mb-2 text-3xl font-bold tracking-tight">Swiss Travel Pass Calculator — Demo</h1>
      <p className="mb-6 text-sm text-muted-foreground">샘플 데이터 기반 최소 구현. 실제 데이터로 교체 시 스키마 동일 유지.</p>
      <ItineraryContainer />
    </main>
  );
}
```

---

### 선택: API 호출형 사용 시 예제 (클라이언트에서 fetch)

```ts
// 클라이언트에서 server action 대신 /api/recommend 호출
const res = await fetch("/api/recommend", { method: "POST", body: JSON.stringify(input) });
const json = await res.json();
```

---

## shadcn/ui 설치 간단 가이드

```bash
# Tailwind 설정 후(shadcn 문서 참고)
npx shadcn@latest init
npx shadcn@latest add button card badge tabs select table
```

* Tailwind theme에서 primary를 스위스 레드/블루 중 택1, radius `2xl` 권장.
* 숫자 정렬: `tabular-nums` 유틸리티 추가(Inter/Manrope 사용 권장).

## 확장 포인트

* **Flex STP**: `dp.ts`에 `optimizeSTPFlex(m일)` 추가(절감액 상위 m일 greedy).
* **Jungfrau VIP**: `AttractionFact.priceJVIP`·지역태그를 활용해 VIP 가격과 차액 비교 로직 추가.
* **세이버 가격곡선**: `SAVER_BASE_BY_CLASS`를 `daysBefore`에 따른 커브 함수로 교체.
* **다익스트라 경로**: 누락 루트 시 via 후보 탐색(시간/환승 가중치).

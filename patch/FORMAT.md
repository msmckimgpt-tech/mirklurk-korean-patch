# 번역값 형식 규약 (코드가 조립하는 문자열)

`patch/20-korean-code.csx` 적용을 전제로, 게임 코드가 값을 이어 붙이는 키의 작성 형식을 정한다.
값의 모양(조사, 공백, 콜론, 어순)에 관해 다른 문서와 다르면 이 문서를 따른다. 말투와 용어는 `translation/STYLE.md`, `translation/GLOSSARY.md`를 따른다.

표기: `파일 [섹션] 키`. 예시의 `⏎`는 코드가 넣는 줄바꿈이다. 번역값에는 줄바꿈이나 `\n`을 넣지 않는다.
예시의 숫자와 키 이름은 게임이 넣는 값이다.

## 1. 기본 규칙: 라벨은 명사, 구두점은 코드가 넣는다

아래 키들은 코드가 `값: 수치` 꼴로 만든다. 값은 **명사형 라벨**로 쓰고, 끝에 콜론·공백·조사를 붙이지 않는다.

| 키 | 화면 예 |
| --- | --- |
| `Items.ini [Category]`의 속성·비용 라벨 (`Weight`, `StackLimit`, `Armor`, `DamageClass`, `MeleeDist`, `RangedDist`, `BonusDamage`, `BreakChance`, `SuccessChance`, `DodgeChance`, `BlockChance`, `Chance`, `Concealment`, `Insulation`, `Comfort`, `Ignitability`, `RiskOfSick`, `PortionsLeft`, `OilLeft`, `Drainer*`, `RepairsWith`, `CraftCost`, `TotalArmor`, `AverageInsulation`, `AverageWaterproof`, `ArmorDistribute`, `WeightCarry`, `MovementSpeed`, `HostileDist`, `HostilityChance`) | `내구도 감소 확률: 5%` 같은 `라벨: 값` |
| `Items.ini [Category]` `UseCost`, `PlacementCost`, `AttackCost`, `EquipCost`, `SearchCost`, `ExamineCost`, `HarvestCost` | `사용 비용: 2`. 커서 옆에서는 `조사 비용:4`처럼 공백 없이 붙는 곳도 있다 |
| `Items.ini [Category]` `MeleeAttack`, `RangedAttack` | `근접 공격:` 뒤에 공격 범위 그림 |
| `UI.ini [Main]` `LEVEL`, `DAYSSURVIVED`, `SKILLPOINTS`, `HITPOINTSNEW`, `ACCIDENTRISK`, `STAMINALEFT`, `FOCUS`, `HUNGER`, `STAMINA`, `WARMTH`, `GETUP` | `생존 일수: 3`, `남은 지구력: 40%`, `일어서기:4` |
| `UI.ini [TTgen]` `Value`, `TotalSales`, `TotalCost` | `판매 합계: ` 뒤에 동전 그림 |
| `UI.ini [AEsGeneral]` `TurnTillDeath` | `죽음까지 남은 턴: 3` |
| `UI.ini [Menus]` `Auto`, `Sensitivity`, `DeadZone`, `ObjectFade`, `CursorMovement`, `ScrollZoom`, `Version` | `자동: 1920x1080`, `감도: 100%`, `버전: 1.0.1.5` |
| `UI.ini [Menus]` `CharEdit4`~`CharEdit6` | `체형: 남성`, `난이도: 보통`, `사망 시: 영구 죽음` |
| `Items.ini [ItemMisc]` `ChopPower` | `벌목력: 3` (숫자만 색이 바뀐다) |

- `Menus` `Male`, `Female`, `Diffs1`~`Diffs3`, `DeathOption0`~`2`, `LeftStick`, `RightStick`, `UI.ini [DamageClasses]`는 위 라벨 뒤에 오는 **값**이다. 짧은 명사로 쓴다.
- `Menus` `CharEdit2`, `CharEdit3`은 뒤에 번호가 붙는다. `머리 모양` → `머리 모양 3`.
- `UI.ini [Journal]` `Entry`: 뒤에 번호가 붙는다. `기록` → `기록 3`.
- **`UI.ini [Menus]` `UIscale`만 예외**다. 코드가 구분자 없이 숫자를 붙이므로 값 끝에 `: `(콜론과 공백)까지 넣는다. `UIscale="UI 배율: "` → `UI 배율: 100%`. 따옴표 안의 마지막 공백을 지우지 않는다.
- `UI.ini [TTgen]` `QuickKey`: **콜론을 넣지 않는다.** 한국어에서는 코드가 `: [M]`을 붙인다. `단축키` → `단축키: [M]`.

## 2. 한국어 어순으로 바뀐 조립

### 2.1 남은 턴: `UI.ini [AEsGeneral] TurnTill` + `UI.ini [Time] DayLabel*`

조립: `<DayLabel><TurnTill>: <턴 수>` (사이에 공백 없음)

- `TurnTill`은 시각 이름 **바로 뒤에 붙는 꼬리말**이다. 조사로 시작한다.
  - `TurnTill="까지 남은 턴"` → `해돋이까지 남은 턴: 12`, `황혼까지 남은 턴: 40`
- 이 자리에 오는 것은 `DayLabel1`(해돋이)과 `DayLabel6`(황혼)이다. `까지`처럼 받침과 상관없는 조사만 쓴다.
- `DayLabel0`~`8`은 단독으로도 표시되므로 조사 없는 명사로 쓴다.

### 2.2 턴당·하루당: `UI.ini [Main] PERTURN`, `PERDAY`

값은 **수치 앞에 오는 말**이다. 괄호 없이 쓴다.

- `PERTURN="턴당"`, `PERDAY="하루당"`
- 상태 효과: `턴당 안정도 -2%`, `턴당 안정도 +1%`
- 수영 중: `턴당 -3%`
- 상태 원형 게이지 보조줄: `턴당 안정도 +0.50%`, 안정도 자신은 `턴당 -1%` (수치 자릿수는 게임의 `string()` 변환을 그대로 쓴다)
- 보관함 속성: `하루당 내구도 감소: 1-3`, `하루당 분실 확률: 5%`

관련 라벨:

- `UI.ini [Main] WELLBEING="안정도"` (게이지에서는 `안정도: 80%`)
- `Items.ini [Category] DurabilityLoss="내구도 감소"`, `LossChance="분실 확률"`. `하루당` 뒤에 자연스럽게 이어지는 명사로 쓴다.

### 2.3 수와 단위: 공백 없이 붙는다

- `Items.ini [Category] Tile`, `Tiles`: 둘 다 `칸` → `원거리 사거리: 6칸`, `빛 반경: 4칸`
- `UI.ini [Main] TURNS`: `턴` → `연소 시간: 5.0턴`, `클레이: 12턴`
- `UI.ini [Main] FOREVER`: `턴 수` 자리를 통째로 대신한다. → `연소 시간: 거의 무한`

값 앞뒤에 공백을 넣지 않는다.

### 2.4 젖음: `UI.ini [EnviroLabels] Wet`

- `Wet="젖음"` → 물방울 아이콘 `젖음 50%`, 아이템 설명 `젖음: 50%`

### 2.5 아이템 사용 팝업: `UI.ini [Pops] ItemUsed`

조립: `<ItemUsed>:⏎<아이템 이름> x<개수>`

- `ItemUsed="아이템 사용"` → `아이템 사용:⏎나뭇가지 x2`
- 콜론과 숫자를 넣지 않는다. 개수 표기 `x2`는 코드가 붙인다(같은 팝업이 쌓여도 이름 속 숫자는 바뀌지 않는다).

### 2.6 제작 재료 줄: `Items.ini [ItemTitles]`

화면: `<아이템 이름> <보유>/<필요>` (예: `마른 나뭇가지 1/3`). 개수 부분만 충족 여부 색이 된다.

- 아이템 이름은 띄어쓰기가 여러 번 있어도 된다. 조사를 붙이지 않은 명사로 쓴다.
- 다른 조립에서도 같은 이름을 쓴다: `아이템 파손: 돌도끼`, `수리 재료: 숫돌`, 제작 제목 `횃불 (x2)`, 지도 제목 `지역 지도 C,3`.

### 2.7 그 밖의 팝업·라벨

| 키 | 조립 | 예 |
| --- | --- | --- |
| `UI.ini [Pops] ItemBroke` | `<값>: <아이템 이름>` | `아이템 파손: 돌도끼` |
| `UI.ini [Pops] Dodge` | `<값>!` | `회피` → `회피!` (느낌표를 넣지 않는다) |
| `Items.ini [Category] Durability` | `<값>: 5 / 10`, `<값> +2`, `<값> + 2 (3/10)` | `내구도` |
| `Items.ini [Category] Waterproof` | `<값>: 20%`, `<값> +10%`, `<값> + 10% (20%)` | `방수` |
| `Items.ini [Category] SparkChance` | `<값> +5%` | `불티 확률` |
| `Items.ini [Category] BurnTime` | `<값>: 5턴`, `<값> + 5` | `연소 시간` |
| `Items.ini [Category] OilLeft` | `<값>: 3 / 10`, `<값> + 5` | `남은 기름` |
| `Items.ini [Category] Portion` (`UI.ini [Main] HUNGER`와 결합) | `<HUNGER>: +20% / <Portion> (+5%)` | `포만감: +20% / 1회분 (+5%)` |
| `UI.ini [Actions] Harvest` | `<값>:  2x  1.5x` (수치 위치에 도끼·칼 아이콘) | `채집`처럼 짧은 명사 |
| `Items.ini [Category] ToolBonus` | `<값>: 1.5x` | `도구 보너스` |

## 3. 나무 이름과 부위: `Nature.ini [Titles]` + `UI.ini [TreeStuff]`

조립: `<나무 이름> <부위>` (한 칸 띄움, 한국어 어순 그대로)

- `Twig="잔가지"`, `Branch="가지"`, `BranchThick="굵은 가지"`, `Trunk="몸통"`, `Stem="줄기"` → `버드나무 굵은 가지`
- 나무 이름과 부위 모두 조사 없는 명사로 쓴다.
- `Fresh0`~`4`는 다음 줄에 단독으로 표시된다. `아주 싱싱함`

## 4. 단축키·괄호가 뒤에 붙는 라벨

코드가 ` (<키>)`를 덧붙인다. 값에는 괄호나 키 이름을 넣지 않는다.

| 키 | 화면 예 |
| --- | --- |
| `UI.ini [KeyNames]`의 빠른 메뉴 항목 (`StatsSkills`, `Equipment`, `Inventory`, `Crafting`, `Hitpoints`, `Journal`, `AutoWalk`, `SearchExamine`, `Rest`, `WeaponDraw`, `Scout`, `JumpStance`, `EndTurn`) | `제작 (C)`, 정찰은 `정찰 (V) 사용 비용: 2 AP` |
| `UI.ini [KeyNames] Codex` | `도감 (F)` |
| `UI.ini [KeyNames] Swap` | `무기 교체 (X): 1` |
| `UI.ini [Actions] LootAll` | `모두 줍기 (G)` |

## 5. 키 치환 토큰 `FFF LLL RRR SSS UUU EEE XXX KKK`

대상: `UI.ini [TTgen]` 전부(`ToUse`, `ToEquip`, `ToPlace`, `ToAim`, `ToConsume`, `ToContinue` 포함), `[TThelper] HelpMenu`, `[Tutorial]`, `[Menus] PressEnter`. 원문에 토큰이 있는 키에만 쓴다.

| 토큰 | 바뀌는 키 |
| --- | --- |
| `FFF` | 도움말(도감) |
| `LLL` / `RRR` | 주 클릭 / 보조 클릭 |
| `SSS` | 강조·보조 키 |
| `UUU` | 사용·확인 |
| `EEE` | 턴 종료 |
| `XXX` | 무기 교체 |
| `KKK` | 엄격 이동 |

### 5.1 공백

- 한국어에서는 토큰이 `[키 이름]`으로만 바뀐다. **공백을 자동으로 넣지 않는다.** 필요한 공백을 값에 직접 쓴다(앞은 보통 한 칸).
- `사용하려면 UUU 키를 누르세요` → `사용하려면 [E] 키를 누르세요`

### 5.2 조사

키 이름은 사용자가 바꿀 수 있다(예: `Space`, `E`, 마우스 버튼 이름). 방법은 두 가지다.

1. 권장 기본형: `LLL 키로`, `RRR 키를`처럼 `키`를 사이에 둔다. 마우스 버튼이 들어갈 수 있는 `LLL`, `RRR`에는 어색할 수 있다.
2. 받침 자동 선택: 토큰 **바로 뒤에 공백 없이** `{받침형/무받침형}`을 쓴다. 코드가 키 이름의 끝소리에 맞춰 하나를 고르고 중괄호를 없앤다.

| 표기 | 키가 `Tab`일 때 | 키가 `E`일 때 | 키가 `L`일 때 |
| --- | --- | --- | --- |
| `UUU{을/를}` | `[Tab]을` | `[E]를` | `[L]을` |
| `UUU{이/가}` | `[Tab]이` | `[E]가` | `[L]이` |
| `UUU{은/는}` | `[Tab]은` | `[E]는` | `[L]은` |
| `UUU{과/와}` | `[Tab]과` | `[E]와` | `[L]과` |
| `UUU{으로/로}` | `[Tab]으로` | `[E]로` | `[L]로` (ㄹ 받침) |
| `UUU{이나/나}` | `[Tab]이나` | `[E]나` | `[L]이나` |

- 순서는 항상 `{받침이 있을 때/없을 때}`이다. `으로/로`는 반드시 이 순서와 이 글자로 쓴다(ㄹ 받침 처리).
- 마우스 버튼처럼 한글 이름(`Keys.ini`)은 마지막 글자의 받침을 판정한다. 영문 키는 한국어 읽기(`L` 엘, `Tab` 탭, `F1` 에프 일)를 기준으로 하고, 목록에 없는 이름은 받침 없음으로 본다.
- `{ }` 표기는 **토큰 바로 뒤에서만** 동작한다. `LLL 키{를/을}`처럼 다른 곳에 쓰면 그대로 화면에 보인다. 위 대상 외의 키(대사, 일지, 팝업)에는 쓰지 않는다.
- 중괄호 표기 뒤에는 어미를 이어 써도 된다. `LLL{으로/로} 선택합니다`

### 5.3 개수

토큰 종류마다 한 문자열에서 앞에서부터 정해진 횟수만 바뀐다. 원문과 같은 개수로 쓴다.

- `[TTgen]`의 번호 키, `[Tutorial]`: 같은 토큰 최대 2개
- `ToUse` 등 `To*`, `HelpMenu`, `PressEnter`: 같은 토큰 1개

`Keys.ini [Keys]` 값은 `[ ]` 안과 키 설정 화면에 그대로 들어간다. 짧게 쓴다. `Unbound`, `Empty`, 마우스 버튼 이름, 방향 이름이 해당한다.

## 6. 방향·좌표 토큰 `CCC`

문자열의 첫 `CCC` 하나만 바뀐다. 중괄호 조사 표기는 쓰지 않는다.

| 쓰는 키 | 들어가는 값 | 작성법 |
| --- | --- | --- |
| `Bestiary.ini [Eir] 203`, `UI.ini [Journal] 7` | `Bestiary.ini [ToTheDir] 0`~`3` | `ToTheDir`은 조사 없이 `북쪽`, `남쪽`, `동쪽`, `서쪽`. 네 낱말 모두 ㄱ 받침이므로 문장에서 `CCC에`, `CCC으로`, `CCC의`를 써도 된다. 예: `CCC에 있는 이웃 구역` |
| `Bestiary.ini [Tain] 201`, `[Clay] 217`, `UI.ini [Journal] 17`, `26` | 지도 좌표 (`C,3`) | 숫자에 따라 조사가 달라지므로 뒤에 명사를 둔다. 예: `지도의 CCC 구역으로` |

## 7. 이어 붙는 문장·문단

| 키 | 조립 | 작성법 |
| --- | --- | --- |
| `UI.ini [TTspec] URinCombat`, `URdowned` | `<값> <도움말>` | 마침표나 느낌표로 끝나는 완결 문장 |
| `UI.ini [AEs] *` | 뒤에 `⏎` 보조 줄이 붙을 수 있음 | 완결 문장 |
| `UI.ini [Weather] Temp0`~`6` | 게이지에서 `온기: 50% <값>`, 단독으로도 표시 | 짧게. `따뜻함`, `매우 추움` |
| `UI.ini [Misc] Entering` + `[LocTitles]` | `<Entering>:⏎<지역 이름>` | `진입 지역` |
| `UI.ini [Misc] CatchingUp` | `<값>...⏎42%` | 말줄임표 없이. `그동안의 자연 변화를 반영하는 중` |
| `UI.ini [TinyScenes] QuitTutorial` | `<값>⏎1.52초` (`초`는 코드가 넣음) | `길게 눌러 튜토리얼 건너뛰기` |
| `UI.ini [TinyScenes] Escorted0`, `Escorted1` | 두 문단 | 각각 완결 문단 |
| `UI.ini [Intro] 0`~`2` | 세 문단 | 각각 완결 문단 |
| `UI.ini [Menus] PleaseRead1`~`5` | 문단 | 각각 완결 문단 |
| `UI.ini [TTgen]` 도감 병합 항목 (8+9+17+31, 10+11+12+13+14, 22+23, 0+44) | 빈 줄로 이어진 한 창 | 길면 창이 가로로 넓어진다. 간결하게 |
| `Items.ini [ItemDesc]`, `[ItemDesc2]` | 두 줄로 따로 표시 | 같은 번호를 한 설명으로 보고 두 줄에 나눈다. 자동 줄바꿈에 기대지 않는다 |
| `Bestiary.ini [Titles]` | `<이름>: 12턴` 등 | 조사 없는 이름 |

## 8. 대화창 파서 (`Bestiary.ini`의 인물 섹션)

- 대사 색은 `''`로 켜고 끈다. 여는 `''` 앞은 문장 처음이나 공백이어야 한다.
- 닫는 `''` 뒤에 조사나 글자를 붙이지 않는다. 그 사이에서 줄이 바뀔 수 있다.
- `*개굴*`은 앞뒤를 띄운 독립 어절로 쓴다.
- 줄은 공백에서만 나뉜다. 띄어쓰기를 지키고 긴 무공백 덩어리를 만들지 않는다.

## 9. 코드가 대신 처리하는 것 (번역값 없음)

- 저장 중·타일 갱신 안내, 외곽선 투명도 슬라이더 설명, 튜토리얼 건너뛰기의 `초`, 게임패드 가상 키보드의 `확인`·`대/소`는 코드에 들어 있다.
- 팝업 표시 시간은 한국어에서 글자 수로도 계산한다. 시간을 늘리려고 공백이나 문장부호를 넣지 않는다.
- UI 배율이 작을 때의 줄 간격은 코드가 보정한다.
- `XP`, `AP`, `FPS`, 키보드·패드 키 이름, 지도 좌표 문자 `A`~`E`, 배수·개수의 `x`는 영문 그대로다.

## 10. 길이 주의

- `Bestiary.ini [MapLocation]`: 지도 그림(160×160)에 직접 그려진다. 8자 안팎으로 짧게 쓴다. 이 값은 지도를 만들 때 그림으로 저장되므로, 이미 만든 지도에는 나중에 고친 값이 반영되지 않는다.
- 팝업, 툴팁 라벨, 버튼은 자동 줄바꿈이 없고 글자 폭만큼 상자가 넓어진다.
- `Items.ini [Category] ArmorDistribute`: 전투의 방어 점수 배분 창은 **이 라벨의 폭만으로** 창 폭을 정하고, 버튼 `UI.ini [TTgen] Done`, `Random`, `Even`은 창 오른쪽에 붙는다. 라벨이 짧으면 `고르게` 버튼이 내 체력 칸을 덮는다. `폭(ArmorDistribute + ": ") ≥ 폭(Done) + 폭(Random) + 폭(Even) + 56`을 지킨다(fnt_gui 글자 폭: 한글 12, 공백 6). 현재 값은 168 ≥ 152이고 영어 원문도 168이다. 네 키 중 하나라도 바꾸면 다시 계산한다. UI 배율과는 무관하다.
- `UI.ini [Menus] CursorMovement`, `ScrollZoom`: 게임패드 설정의 안내 상자 폭은 `CursorMovement + RightStick + 12`로 정해진다. `ScrollZoom + ": "`의 폭은 `CursorMovement`의 폭에 12를 더한 값을 넘지 않아야 한다.
- 모든 키를 빠짐없이 넣는다. 빠진 키는 `unknown`으로 보이고, 일부 키는 게임이 파일에 `unknown`을 써 넣는다.

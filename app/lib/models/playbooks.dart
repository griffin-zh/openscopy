// Visual-first beginner playbooks and non-biological artifact reference metadata (bilingual).

enum GuideStepIcon { crop, stabilize, stack, timelapse, isp, darkfield, ai }

class MicroPlaybook {
  const MicroPlaybook({
    required this.id,
    required this.tagZh,
    required this.tagEn,
    required this.titleZh,
    required this.titleEn,
    required this.captureTipZh,
    required this.captureTipEn,
    required this.gifAsset,
    required this.leftBadgeZh,
    required this.leftBadgeEn,
    required this.rightBadgeZh,
    required this.rightBadgeEn,
    required this.steps,
    required this.sampleRelPath,
    this.demoRelPath = '',
  });

  final String id;
  final String tagZh;
  final String tagEn;
  final String titleZh;
  final String titleEn;
  final String captureTipZh;
  final String captureTipEn;
  final String gifAsset;
  final String leftBadgeZh;
  final String leftBadgeEn;
  final String rightBadgeZh;
  final String rightBadgeEn;
  final List<GuideStepIcon> steps;
  final String sampleRelPath;
  final String demoRelPath;

  String tag(bool zh) => zh ? tagZh : tagEn;
  String title(bool zh) => zh ? titleZh : titleEn;
  String captureTip(bool zh) => zh ? captureTipZh : captureTipEn;
  String leftBadge(bool zh) => zh ? leftBadgeZh : leftBadgeEn;
  String rightBadge(bool zh) => zh ? rightBadgeZh : rightBadgeEn;
}

class ArtifactGuideItem {
  const ArtifactGuideItem({
    required this.id,
    required this.nameZh,
    required this.nameEn,
    required this.looksLikeZh,
    required this.looksLikeEn,
    required this.howToAvoidZh,
    required this.howToAvoidEn,
  });

  final String id;
  final String nameZh;
  final String nameEn;
  final String looksLikeZh;
  final String looksLikeEn;
  final String howToAvoidZh;
  final String howToAvoidEn;

  String name(bool zh) => zh ? nameZh : nameEn;
  String looksLike(bool zh) => zh ? looksLikeZh : looksLikeEn;
  String howToAvoid(bool zh) => zh ? howToAvoidZh : howToAvoidEn;
}

const kHomePlaybooks = <MicroPlaybook>[
  MicroPlaybook(
    id: 'pollen_stack',
    tagZh: '焦点堆叠',
    tagEn: 'Focus Stack',
    titleZh: '扫焦合成全焦面大图',
    titleEn: 'Z-Sweep Focus Stack',
    captureTipZh: '固定载物台，拧准焦录 3–5 秒扫焦',
    captureTipEn: 'Roll focus blur -> sharp -> blur (3-5 s)',
    gifAsset: 'assets/guides/focus_stack_ab.gif',
    leftBadgeZh: '单焦面扫掠',
    leftBadgeEn: 'Raw Z-Sweep',
    rightBadgeZh: '全焦面成片',
    rightBadgeEn: 'All-in-Focus',
    steps: [GuideStepIcon.stack, GuideStepIcon.isp],
    sampleRelPath: '03_focus_stack/04_1l7of7k_trichomes.mp4',
    demoRelPath: '02_pollen_focus_sweep_demo.mp4',
  ),
  MicroPlaybook(
    id: 'salt_timelapse',
    tagZh: '延时浓缩',
    tagEn: 'Time-Lapse',
    titleZh: '细胞分裂 / 结晶延时',
    titleEn: 'Mitosis & Crystal Time-Lapse',
    captureTipZh: '固定机位长录或导入连拍序列',
    captureTipEn: 'Fixed stage clip or TIFF/PNG sequence',
    gifAsset: 'assets/guides/timelapse_ab.gif',
    leftBadgeZh: '1× 原片',
    leftBadgeEn: '1x Raw',
    rightBadgeZh: '稳像浓缩',
    rightBadgeEn: 'Stabilized TL',
    steps: [GuideStepIcon.timelapse, GuideStepIcon.stabilize, GuideStepIcon.isp],
    sampleRelPath: '06_timelapse_scale/01_14r59rc_ciliate_divides_6m20s_raw.mp4',
  ),
  MicroPlaybook(
    id: 'eyepiece_phone',
    tagZh: '目镜直拍',
    tagEn: 'Eyepiece',
    titleZh: '手机贴目镜去黑圈稳像',
    titleEn: 'Eyepiece Auto-Crop & Stabilize',
    captureTipZh: '手机贴目镜直录，自动裁圆框防抖',
    captureTipEn: 'Handheld phone clip; auto-crops circle',
    gifAsset: 'assets/guides/eyepiece_ab.gif',
    leftBadgeZh: '圆框抖动',
    leftBadgeEn: 'Shaky Circle',
    rightBadgeZh: '满幅稳像',
    rightBadgeEn: 'Cropped & Steady',
    steps: [GuideStepIcon.crop, GuideStepIcon.stabilize, GuideStepIcon.isp],
    sampleRelPath: '02_eyepiece_crop/01_1vvde5q_my_first_tardigrade.mp4',
    demoRelPath: '01_eyepiece_live_demo.mp4',
  ),
  MicroPlaybook(
    id: 'darkfield_fx',
    tagZh: '暗场偏振',
    tagEn: 'Darkfield',
    titleZh: '暗场 / 偏振护黑降噪',
    titleEn: 'Darkfield Black-Floor Denoise',
    captureTipZh: '压暗灰雾彩噪，保留黑底发光体',
    captureTipEn: 'Clamps black floor & chroma noise',
    gifAsset: 'assets/guides/darkfield_ab.gif',
    leftBadgeZh: '灰雾彩噪',
    leftBadgeEn: 'Noisy Haze',
    rightBadgeZh: '纯黑通透',
    rightBadgeEn: 'Crisp Black',
    steps: [GuideStepIcon.stabilize, GuideStepIcon.darkfield],
    sampleRelPath: '04_darkfield_polarized/04_1qg15dz_rotifer_in_semi_darkfield.mp4',
    demoRelPath: '03_darkfield_crystal_demo.mp4',
  ),
  MicroPlaybook(
    id: 'pond_water',
    tagZh: '活体追踪',
    tagEn: 'Live AI',
    titleZh: '池塘微生物增强与识别',
    titleEn: 'Pond Microbe ISP & AI Track',
    captureTipZh: '透明活体浮雕增透 + 实时物种框',
    captureTipEn: 'Pseudo-phase clarity + live AI boxes',
    gifAsset: 'assets/guides/live_ai_ab.gif',
    leftBadgeZh: '低对比原片',
    leftBadgeEn: 'Low Contrast',
    rightBadgeZh: '增透+AI框',
    rightBadgeEn: 'ISP + AI ROI',
    steps: [GuideStepIcon.isp, GuideStepIcon.ai],
    sampleRelPath: '05_water_id_ml/02_1rhbtc8_stentor.mp4',
    demoRelPath: '01_eyepiece_live_demo.mp4',
  ),
];

const kArtifactGuides = <ArtifactGuideItem>[
  ArtifactGuideItem(
    id: 'bubble',
    nameZh: '气泡（易误认细胞）',
    nameEn: 'Air Bubble (Not a Cell)',
    looksLikeZh: '粗黑折射圆环 · 中心透亮 · 压片变形',
    looksLikeEn: 'Thick black ring · bright core · deforms',
    howToAvoidZh: '盖玻片 45° 斜贴水滴缓放',
    howToAvoidEn: 'Lower coverslip gently at 45°',
  ),
  ArtifactGuideItem(
    id: 'fiber',
    nameZh: '棉纸纤维（易误认线虫）',
    nameEn: 'Cotton Fiber (Not a Worm)',
    looksLikeZh: '扁平扭曲丝带 · 僵硬不游动',
    looksLikeEn: 'Flat rigid ribbon · zero motion',
    howToAvoidZh: '镜纸单向轻拭玻片',
    howToAvoidEn: 'Wipe slide one-way with lens tissue',
  ),
  ArtifactGuideItem(
    id: 'dust',
    nameZh: '镜片灰尘 / 暗角',
    nameEn: 'Optics Dust & Vignette',
    looksLikeZh: '移玻片不动 · 转目镜跟转',
    looksLikeEn: 'Stays fixed when moving slide',
    howToAvoidZh: '开启平场暗角消除自动扣除',
    howToAvoidEn: 'Removed automatically by Flat-Field',
  ),
];

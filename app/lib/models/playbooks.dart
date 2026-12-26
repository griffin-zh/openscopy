// Beginner playbooks and common non-biological artifact reference cards (bilingual).

class MicroPlaybook {
  const MicroPlaybook({
    required this.id,
    required this.tagZh,
    required this.tagEn,
    required this.titleZh,
    required this.titleEn,
    required this.specimenZh,
    required this.specimenEn,
    required this.captureTipZh,
    required this.captureTipEn,
    required this.recommendedActionZh,
    required this.recommendedActionEn,
    required this.sampleRelPath,
    this.demoRelPath = '',
  });

  final String id;
  final String tagZh;
  final String tagEn;
  final String titleZh;
  final String titleEn;
  final String specimenZh;
  final String specimenEn;
  final String captureTipZh;
  final String captureTipEn;
  final String recommendedActionZh;
  final String recommendedActionEn;
  final String sampleRelPath;
  final String demoRelPath;

  String tag(bool zh) => zh ? tagZh : tagEn;
  String title(bool zh) => zh ? titleZh : titleEn;
  String specimen(bool zh) => zh ? specimenZh : specimenEn;
  String captureTip(bool zh) => zh ? captureTipZh : captureTipEn;
  String recommendedAction(bool zh) => zh ? recommendedActionZh : recommendedActionEn;
}

class ArtifactGuideItem {
  const ArtifactGuideItem({
    required this.nameZh,
    required this.nameEn,
    required this.looksLikeZh,
    required this.looksLikeEn,
    required this.howToAvoidZh,
    required this.howToAvoidEn,
  });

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
    id: 'eyepiece_phone',
    tagZh: '零配件入门',
    tagEn: 'Phone Eyepiece',
    titleZh: '手机直对目镜去黑圈与稳像',
    titleEn: 'Smartphone Eyepiece Auto-Crop & Stabilize',
    specimenZh: '手持手机对准目镜拍出的圆框抖动视频',
    specimenEn: 'Handheld circular-border phone clips shot through an eyepiece',
    captureTipZh: '直接把手机贴近目镜录完导入，无需手动裁剪黑边或调白平衡。',
    captureTipEn:
        'Record straight through the eyepiece; OpenScopy auto-crops the dark circle, flattens vignette, and stabilizes shake.',
    recommendedActionZh: '一键裁黑圈 + 平场 + 防抖',
    recommendedActionEn: 'Auto-Crop + Flat-Field + Stabilize',
    sampleRelPath: '02_eyepiece_crop/01_1vvde5q_my_first_tardigrade.mp4',
    demoRelPath: '01_eyepiece_live_demo.mp4',
  ),
  MicroPlaybook(
    id: 'pollen_stack',
    tagZh: '扫焦全焦面',
    tagEn: 'Focus Stacking',
    titleZh: '花蕊花粉 / 硅藻表面扫焦堆叠',
    titleEn: 'Z-Sweep Video Focus Stacking (EDF)',
    specimenZh: '花粉刺、毛状体、昆虫翅膀、硅藻壳',
    specimenEn: 'Pollen spines, leaf trichomes, diatom frustules, insect wings',
    captureTipZh: '保持载物台不动，开录像后慢慢拧一圈细准焦螺旋（糊→清→糊）录 3–5 秒。',
    captureTipEn:
        'Keep the stage steady and slowly roll fine focus from blur -> sharp -> blur over a 3-5 s clip.',
    recommendedActionZh: '一键合成全焦面静态超清大图',
    recommendedActionEn: '1-Click All-in-Focus High-Res Still',
    sampleRelPath: '03_focus_stack/01_1tph0vj_pretty_pollen_or_medieval_ma.mp4',
    demoRelPath: '02_pollen_focus_sweep_demo.mp4',
  ),
  MicroPlaybook(
    id: 'darkfield_fx',
    tagZh: '黑底大片',
    tagEn: 'Darkfield / Polarized',
    titleZh: 'DIY 暗场 / 偏振晶体降噪增强',
    titleEn: 'DIY Darkfield & Polarized Crystal Grading',
    specimenZh: '黑底发光水熊虫、偏振彩色晶体',
    specimenEn: 'Glowing pond organisms on black ground, birefringent crystals',
    captureTipZh: '在聚光镜下方放圆形黑纸片做成简易暗场，拖入后自动保护纯黑背景降彩噪。',
    captureTipEn:
        'Place a patch stop under the condenser; OpenScopy suppresses background chroma noise without lifting true black.',
    recommendedActionZh: '暗场降噪增强预设',
    recommendedActionEn: 'Darkfield Black-Floor Denoise Preset',
    sampleRelPath: '04_darkfield_polarized/01_1u3mdy9_reflected_rheinberg_tardigra.mp4',
    demoRelPath: '03_darkfield_crystal_demo.mp4',
  ),
  MicroPlaybook(
    id: 'pond_water',
    tagZh: '活体推荐',
    tagEn: 'Live Pond Water',
    titleZh: '苔藓挤水 / 池塘水找微生物',
    titleEn: 'Pond Water & Moss Microorganism Hunt',
    specimenZh: '水熊虫、轮虫、草履虫、硅藻',
    specimenEn: 'Tardigrades, rotifers, ciliates, amoebae, diatoms',
    captureTipZh: '10x–40x 明场或暗场录制 15 秒活体游动；手机对目镜黑边无需手动裁。',
    captureTipEn:
        'Record 10-15 s at 10x-40x dry objective (40x-400x total) with a 0.17 mm coverslip.',
    recommendedActionZh: '一键画质拯救 + 可选 AI 认生物',
    recommendedActionEn: 'Micro-ISP Clarity + Optional AI Tracking',
    sampleRelPath: '05_water_id_ml/05_1nz4ymx_rotifer_and_amoeba.mp4',
    demoRelPath: '01_eyepiece_live_demo.mp4',
  ),
  MicroPlaybook(
    id: 'salt_timelapse',
    tagZh: '延时大片',
    tagEn: 'Time-Lapse',
    titleZh: '食盐 / 维生素 C 结晶与细胞分裂',
    titleEn: 'Crystallization & Cell Division Time-Lapse',
    specimenZh: '盐糖偏振结晶、草履虫分裂、池塘生态',
    specimenEn: 'Salt/vitamin-C crystals, ciliate mitosis, multi-hour TIFF sequences',
    captureTipZh: '滴一滴浓溶液固定机位录 3–10 分钟（或导入定时连拍照片文件夹）。',
    captureTipEn:
        'Record a multi-minute fixed-stage clip or import a numbered 8/16-bit TIFF/PNG sequence folder.',
    recommendedActionZh: '一键延时大片（去闪烁 + 防漂移）',
    recommendedActionEn: 'Deflickered & Drift-Locked Time-Lapse',
    sampleRelPath: '06_timelapse_scale/01_14r59rc_ciliate_divides_6m20s_raw.mp4',
  ),
];

const kArtifactGuides = <ArtifactGuideItem>[
  ArtifactGuideItem(
    nameZh: '空气气泡（最常误认为细胞或虫卵）',
    nameEn: 'Air Bubble (Often Mistaken for Cells or Cysts)',
    looksLikeZh: '边缘有粗厚纯黑圆环，中心透亮，轻碰盖玻片会变形融合。',
    looksLikeEn:
        'Thick pitch-black refractive outer ring with a bright clear center; deforms when pressing the coverslip.',
    howToAvoidZh: '将盖玻片一侧以 45° 斜靠水滴边缘再缓缓放下，可减少 80% 气泡。',
    howToAvoidEn:
        'Touch one edge of the coverslip to the drop at 45 degrees and lower gently to prevent trapped air.',
  ),
  ArtifactGuideItem(
    nameZh: '棉纤维 / 纸屑（最常误认为线虫或寄生虫）',
    nameEn: 'Cotton / Paper Fiber (Often Mistaken for Nematodes or Parasites)',
    looksLikeZh: '扁平扭曲丝带状、边界反光僵硬、完全不会自主扭动或伸缩。',
    looksLikeEn:
        'Flat twisted ribbon with rigid birefringent edges and zero internal organs or active locomotion.',
    howToAvoidZh: '用镜纸单向轻拭载玻片；本软件不提供任何人体医疗诊断。',
    howToAvoidEn:
        'Wipe slides in one direction with lens tissue. OpenScopy never provides human clinical diagnosis.',
  ),
  ArtifactGuideItem(
    nameZh: '镜头灰尘 / 暗角黑点',
    nameEn: 'Optics Dust & Illumination Vignetting',
    looksLikeZh: '移动载物台时黑点停在画面原地不动，旋转目镜时跟着转。',
    looksLikeEn:
        'Dark spots stay stationary when moving the slide; spots on the eyepiece rotate when you twist the eyepiece.',
    howToAvoidZh: '拍一张空视野参考图启用平场校正，或直接开启 OpenScopy 盲平场自动去除。',
    howToAvoidEn:
        'Enable OpenScopy flat-field / lens-shading correction to remove fixed dust shadows and vignetting.',
  ),
];

// Beginner playbooks (7-day home specimens) and common artifact reference cards.

class MicroPlaybook {
  const MicroPlaybook({
    required this.id,
    required this.tag,
    required this.title,
    required this.specimen,
    required this.captureTip,
    required this.recommendedAction,
    required this.sampleRelPath,
  });

  final String id;
  final String tag;
  final String title;
  final String specimen;
  final String captureTip;
  final String recommendedAction;
  final String sampleRelPath;
}

class ArtifactGuideItem {
  const ArtifactGuideItem({
    required this.name,
    required this.looksLike,
    required this.howToAvoid,
  });

  final String name;
  final String looksLike;
  final String howToAvoid;
}

const kHomePlaybooks = <MicroPlaybook>[
  MicroPlaybook(
    id: 'pond_water',
    tag: '活体推荐',
    title: '苔藓挤水 / 池塘水找微生物',
    specimen: '水熊虫、轮虫、草履虫、硅藻',
    captureTip: '10x–40x 明场或暗场录制 15 秒活体游动；手机对目镜黑边无需手动裁。',
    recommendedAction: '一键画质拯救 + AI 认生物',
    sampleRelPath: '05_water_id_ml/05_1nz4ymx_rotifer_and_amoeba.mp4',
  ),
  MicroPlaybook(
    id: 'pollen_stack',
    tag: '扫焦全焦面',
    title: '花蕊花粉 / 叶片表面扫焦',
    specimen: '花粉刺、毛状体、昆虫翅膀、硅藻壳',
    captureTip: '保持载物台不动，开录像后慢慢拧一圈细准焦螺旋（糊→清→糊）录 3–5 秒。',
    recommendedAction: '一键合成全焦面静态超清大图',
    sampleRelPath: '03_focus_stack/01_1tph0vj_pretty_pollen_or_medieval_ma.mp4',
  ),
  MicroPlaybook(
    id: 'eyepiece_phone',
    tag: '零配件入门',
    title: '手机直对目镜去黑圈',
    specimen: '任意手持手机对准目镜拍出的圆框视频',
    captureTip: '直接把手机贴近目镜录完导入，无需手动裁剪和调色。',
    recommendedAction: '一键裁黑圈 + 平场 + 防抖',
    sampleRelPath: '02_eyepiece_crop/01_1vvde5q_my_first_tardigrade.mp4',
  ),
  MicroPlaybook(
    id: 'salt_timelapse',
    tag: '延时大片',
    title: '食盐 / 维生素 C 结晶与细胞分裂',
    specimen: '盐糖偏振结晶、草履虫分裂、池塘生态',
    captureTip: '滴一滴浓溶液固定机位录 3–10 分钟（或导入定时连拍照片文件夹）。',
    recommendedAction: '一键延时大片（去闪烁 + 防漂移）',
    sampleRelPath: '06_timelapse_scale/01_14r59rc_ciliate_divides_6m20s_raw.mp4',
  ),
  MicroPlaybook(
    id: 'darkfield_fx',
    tag: '黑底大片',
    title: 'DIY 暗场 / 偏振光观察',
    specimen: '黑底发光水熊虫、偏振彩色晶体',
    captureTip: '在聚光镜下方放圆形黑纸片做成简易暗场，拖入后自动保护纯黑背景降彩噪。',
    recommendedAction: '暗场降噪增强预设',
    sampleRelPath: '04_darkfield_polarized/01_1u3mdy9_reflected_rheinberg_tardigra.mp4',
  ),
];

const kArtifactGuides = <ArtifactGuideItem>[
  ArtifactGuideItem(
    name: '空气气泡（最常误认为细胞或虫卵）',
    looksLike: '边缘有粗厚纯黑圆环，中心透亮，轻碰盖玻片会变形融合。',
    howToAvoid: '将盖玻片一侧以 45° 斜靠水滴边缘再缓缓放下，可减少 80% 气泡。',
  ),
  ArtifactGuideItem(
    name: '棉纤维 / 纸屑（最常误认为线虫或寄生虫）',
    looksLike: '扁平扭曲丝带状、边界反光僵硬、完全不会自主扭动或伸缩。',
    howToAvoid: '用镜纸单向轻拭载玻片；本软件不提供任何人体医疗诊断。',
  ),
  ArtifactGuideItem(
    name: '镜头灰尘 / 暗角黑点',
    looksLike: '移动载物台时黑点停在画面原地不动，旋转目镜时跟着转。',
    howToAvoid: '拍一张空视野参考图启用平场校正，或直接开启 OpenScopy 盲平场自动去除。',
  ),
];

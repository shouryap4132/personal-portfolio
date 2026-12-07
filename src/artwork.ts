import {
  BoxGeometry,
  BufferGeometry,
  Color,
  Mesh,
  OrthographicCamera,
  PerspectiveCamera,
  PlaneGeometry,
  Scene,
  ShaderMaterial,
  SphereGeometry,
  TorusGeometry,
  Vector3,
  WebGLRenderer,
  WebGLRenderTarget,
} from "three";

/*
 * The artwork is drawn in two passes:
 *   1. A lit 3D solid is rendered off screen (red = light, alpha = silhouette).
 *   2. A line screen turns that picture into horizontal bars. Nothing is grey:
 *      tone comes only from how thick each bar is.
 */

const solidVertex = /* glsl */ `
  varying vec3 vNormal;
  void main() {
    vNormal = normalize(normalMatrix * normal);
    gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
  }
`;

const solidFragment = /* glsl */ `
  uniform vec3 uLight;
  varying vec3 vNormal;
  void main() {
    float light = dot(normalize(vNormal), normalize(uLight)) * 0.5 + 0.5;
    gl_FragColor = vec4(light, 0.0, 0.0, 1.0);
  }
`;

const screenVertex = /* glsl */ `
  varying vec2 vUv;
  void main() {
    vUv = uv;
    gl_Position = vec4(position.xy, 0.0, 1.0);
  }
`;

const screenFragment = /* glsl */ `
  uniform sampler2D uSolid;
  uniform vec3 uPaper;
  uniform float uLines;
  uniform float uReveal;
  varying vec2 vUv;

  void main() {
    float y = (1.0 - vUv.y) * uLines;
    float line = floor(y);
    float down = (line + 0.5) / uLines;

    // One sample per bar, so silhouettes step from line to line.
    vec4 solid = texture2D(uSolid, vec2(vUv.x, 1.0 - down));
    float light = solid.r / max(solid.a, 0.001);

    float background = mix(0.97, 0.13, down);
    // Never thicker than the bars behind it, which keeps the silhouette clean.
    float shape = min(mix(0.72, 0.1, smoothstep(0.2, 0.8, light)), background * 0.85);
    float thickness = mix(background, shape, solid.a);

    // Bars open from the top down when the page loads.
    thickness *= smoothstep(0.0, 1.0, uReveal * 2.0 - down);

    float soft = fwidth(y);
    float distanceToBar = abs(fract(y) - 0.5) - thickness * 0.5;
    float bar = 1.0 - smoothstep(-soft * 0.5, soft * 0.5, distanceToBar);
    bar *= step(0.001, thickness);

    gl_FragColor = vec4(mix(uPaper, vec3(0.0), bar), 1.0);
  }
`;

export interface Artwork {
  /** Values to animate. Call invalidate() after changing them. */
  state: {
    reveal: number;
    scale: number;
    x: number;
    y: number;
    sink: number;
    turnX: number;
    turnY: number;
  };
  invalidate(): void;
  nextShape(): void;
  /** Draws only if something changed and the canvas is on screen. */
  render(): void;
}

export function createArtwork(canvas: HTMLCanvasElement): Artwork {
  const renderer = new WebGLRenderer({ canvas, antialias: false });
  const target = new WebGLRenderTarget(1, 1, { samples: 4 });

  const solids: { geometry: BufferGeometry; tilt: [number, number] }[] = [
    { geometry: new SphereGeometry(1, 96, 64), tilt: [0, 0] },
    { geometry: new TorusGeometry(0.82, 0.36, 48, 128), tilt: [-0.6, 0.45] },
    { geometry: new BoxGeometry(1.35, 1.35, 1.35), tilt: [0.5, 0.7] },
  ];
  let current = 0;

  const light = new Vector3();
  const solidMaterial = new ShaderMaterial({
    vertexShader: solidVertex,
    fragmentShader: solidFragment,
    uniforms: { uLight: { value: light } },
  });
  const solid = new Mesh(solids[0].geometry, solidMaterial);
  const solidScene = new Scene().add(solid);
  const camera = new PerspectiveCamera(30, 1, 0.1, 20);
  camera.position.z = 7.1;

  // The shader writes straight to the screen, so keep the CSS value as is (no colour conversion).
  const paper = new Color().setRGB(0xf5 / 255, 0xf5 / 255, 0xf5 / 255);
  const screenMaterial = new ShaderMaterial({
    vertexShader: screenVertex,
    fragmentShader: screenFragment,
    uniforms: {
      uSolid: { value: target.texture },
      uPaper: { value: paper },
      uLines: { value: 41 },
      uReveal: { value: 0 },
    },
    depthTest: false,
  });
  const screenScene = new Scene().add(new Mesh(new PlaneGeometry(2, 2), screenMaterial));
  const screenCamera = new OrthographicCamera(-1, 1, 1, -1, 0, 1);

  const state = { reveal: 0, scale: 1, x: 0, y: 0, sink: 0, turnX: 0, turnY: 0 };
  let dirty = true;
  let visible = true;

  new ResizeObserver(() => {
    const { clientWidth: width, clientHeight: height } = canvas;
    if (!width || !height) return;
    const ratio = Math.min(window.devicePixelRatio, 2);
    renderer.setPixelRatio(ratio);
    renderer.setSize(width, height, false);
    target.setSize(Math.round(width * ratio), Math.round(height * ratio));
    camera.aspect = width / height;
    camera.updateProjectionMatrix();
    dirty = true;
    render();
  }).observe(canvas);

  new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
  }).observe(canvas);

  function render() {
    if (!dirty || !visible) return;
    dirty = false;

    const { tilt } = solids[current];
    solid.position.set(state.x * 0.28, state.y * 0.2 - state.sink * 1.6, 0);
    solid.rotation.set(tilt[0] - state.turnY * 0.5, tilt[1] + state.turnX * 0.7, 0);
    solid.scale.setScalar(Math.max(state.scale, 0.0001));
    light.set(-0.35 + state.turnX * 0.9, 0.45 + state.turnY * 0.8, 0.9);
    screenMaterial.uniforms.uReveal.value = state.reveal;

    renderer.setRenderTarget(target);
    renderer.setClearColor(0x000000, 0);
    renderer.clear();
    renderer.render(solidScene, camera);
    renderer.setRenderTarget(null);
    renderer.render(screenScene, screenCamera);
  }

  return {
    state,
    invalidate: () => {
      dirty = true;
    },
    nextShape: () => {
      current = (current + 1) % solids.length;
      solid.geometry = solids[current].geometry;
      dirty = true;
    },
    render,
  };
}

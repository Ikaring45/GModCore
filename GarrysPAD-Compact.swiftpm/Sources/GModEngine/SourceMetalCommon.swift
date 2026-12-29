// Converted Source shader helpers from the 5198d80 snapshot. See Notices/Source.
enum SourceMetalCommon {
    static let text = #"""

#define PAD_SOURCE_COMMON 1
#define PIXEL_FOG_TYPE_NONE 0
#define PIXEL_FOG_TYPE_RANGE 1
#define PIXEL_FOG_TYPE_HEIGHT 2
inline float SrgbGammaToLinear( float flSrgbGammaValue )
{
float x = saturate( flSrgbGammaValue );
return ( x <= 0.04045f ) ? ( x / 12.92f ) : ( pow( ( x + 0.055f ) / 1.055f, 2.4f ) );
}
inline float SrgbLinearToGamma( float flLinearValue )
{
float x = saturate( flLinearValue );
return ( x <= 0.0031308f ) ? ( x * 12.92f ) : ( 1.055f * pow( x, ( 1.0f / 2.4f ) ) ) - 0.055f;
}
inline float CalcWaterFogAlpha( const float flWaterZ, const float flEyePosZ, const float flWorldPosZ, const float flProjPosZ, const float flFogOORange )
{

float flDepthFromWater = flWaterZ - flWorldPosZ;








float flDepthFromEye = flEyePosZ - flWorldPosZ;
float f = saturate(flDepthFromWater * (1.0/flDepthFromEye));


return saturate(f * flProjPosZ * flFogOORange);
}
inline float CalcRangeFog( const float flProjPosZ, const float flFogStartOverRange, const float flFogMaxDensity, const float flFogOORange )
{
#if !(defined(SHADER_MODEL_PS_1_1) || defined(SHADER_MODEL_PS_1_4) || defined(SHADER_MODEL_PS_2_0))
return saturate( min( flFogMaxDensity, (flProjPosZ * flFogOORange) - flFogStartOverRange ) );
#else
return 0.0f;
#endif
}
inline float3 BlendPixelFog( const float3 vShaderColor, float pixelFogFactor, const float3 vFogColor, const int iPIXELFOGTYPE )
{
if( iPIXELFOGTYPE == PIXEL_FOG_TYPE_RANGE )
{
#	if !(defined(SHADER_MODEL_PS_1_1) || defined(SHADER_MODEL_PS_1_4) || defined(SHADER_MODEL_PS_2_0))
pixelFogFactor = saturate( pixelFogFactor );
return mix( vShaderColor.rgb, vFogColor.rgb, pixelFogFactor * pixelFogFactor );
#	else
return vShaderColor;
#	endif
}
else if( iPIXELFOGTYPE == PIXEL_FOG_TYPE_HEIGHT )
{
return mix( vShaderColor.rgb, vFogColor.rgb, saturate( pixelFogFactor ) );
}
else if( iPIXELFOGTYPE == PIXEL_FOG_TYPE_NONE )
{
return vShaderColor;
}
return vShaderColor;
}
#define TCOMBINE_RGB_EQUALS_BASE_x_DETAILx2 0
#define TCOMBINE_RGB_ADDITIVE 1
#define TCOMBINE_DETAIL_OVER_BASE 2
#define TCOMBINE_FADE 3
#define TCOMBINE_BASE_OVER_DETAIL 4
#define TCOMBINE_RGB_ADDITIVE_SELFILLUM 5
#define TCOMBINE_RGB_ADDITIVE_SELFILLUM_THRESHOLD_FADE 6
#define TCOMBINE_MOD2X_SELECT_TWO_PATTERNS 7
#define TCOMBINE_MULTIPLY 8
#define TCOMBINE_MASK_BASE_BY_DETAIL_ALPHA 9
#define TCOMBINE_SSBUMP_BUMP 10
#define TCOMBINE_SSBUMP_NOBUMP 11
inline float4 TextureCombine( float4 baseColor, float4 detailColor, int combine_mode,
float fBlendFactor )
{
if ( combine_mode == TCOMBINE_MOD2X_SELECT_TWO_PATTERNS)
{
float3 dc=float3(mix(detailColor.r,detailColor.a, baseColor.a));
baseColor.rgb*=mix(float3(1,1,1),2.0*dc,fBlendFactor);
}
if ( combine_mode == TCOMBINE_RGB_EQUALS_BASE_x_DETAILx2)
baseColor.rgb*=mix(float3(1,1,1),2.0*detailColor.rgb,fBlendFactor);
if ( combine_mode == TCOMBINE_RGB_ADDITIVE )
baseColor.rgb += fBlendFactor * detailColor.rgb;
if ( combine_mode == TCOMBINE_DETAIL_OVER_BASE )
{
float fblend=fBlendFactor * detailColor.a;
baseColor.rgb = mix( baseColor.rgb, detailColor.rgb, fblend);
}
if ( combine_mode == TCOMBINE_FADE )
{
baseColor = mix( baseColor, detailColor, fBlendFactor);
}
if ( combine_mode == TCOMBINE_BASE_OVER_DETAIL )
{
float fblend=fBlendFactor * (1-baseColor.a);
baseColor.rgb = mix( baseColor.rgb, detailColor.rgb, fblend );
baseColor.a = detailColor.a;
}
if ( combine_mode == TCOMBINE_MULTIPLY )
{
baseColor = mix( baseColor, baseColor*detailColor, fBlendFactor);
}

if (combine_mode == TCOMBINE_MASK_BASE_BY_DETAIL_ALPHA )
{
baseColor.a = mix( baseColor.a, baseColor.a*detailColor.a, fBlendFactor );
}
if ( combine_mode == TCOMBINE_SSBUMP_NOBUMP )
{
baseColor.rgb = baseColor.rgb * dot(detailColor.rgb, float3(2.0f/3.0f));
}
return baseColor;
}
inline float3 TextureCombinePostLighting( float3 lit_baseColor, float4 detailColor, int combine_mode,
float fBlendFactor )
{
if ( combine_mode == TCOMBINE_RGB_ADDITIVE_SELFILLUM )
lit_baseColor += fBlendFactor * detailColor.rgb;
if ( combine_mode == TCOMBINE_RGB_ADDITIVE_SELFILLUM_THRESHOLD_FADE )
{







float f = fBlendFactor - 0.5;
float fMult = (f >= 0) ? 1.0/fBlendFactor : 4*fBlendFactor;
float fAdd = (f >= 0) ? 1.0-fMult : -0.5*fMult;
lit_baseColor += saturate(fMult * detailColor.rgb + fAdd);
}
return lit_baseColor;
}
inline float PADWaterFresnel(float3 vEyeVect, float3 vNormal, float waterFogDepthValue, bool fadeAtShore) {
float fNdotV = saturate( dot( vEyeVect, vNormal ) );
float fFresnel = pow( 1.0f - fNdotV, 5.0f );

if (fadeAtShore) {

fFresnel *= saturate( ( waterFogDepthValue - 0.05f ) * 20.0f );
}
return fFresnel;
}
inline float3 PADStudioAmbient(float3 worldNormal, float3 px, float3 nx, float3 py, float3 ny, float3 pz, float3 nz) {
float3 cAmbientCubeX[2]={px,nx}, cAmbientCubeY[2]={py,ny}, cAmbientCubeZ[2]={pz,nz};
float3 nSquared = worldNormal * worldNormal;
int3 isNegative = {worldNormal.x<0?1:0,worldNormal.y<0?1:0,worldNormal.z<0?1:0};
float3 linearColor;
linearColor = nSquared.x * cAmbientCubeX[isNegative.x] +
nSquared.y * cAmbientCubeY[isNegative.y] +
nSquared.z * cAmbientCubeZ[isNegative.z];
return linearColor;
}
inline float PADStudioCosine(float3 worldNormal, float3 lightDir, bool bHalfLambert) {
float NDotL = dot( worldNormal, lightDir );

if ( !bHalfLambert )
{
NDotL = max( 0.0f, NDotL );
}
else
{
NDotL = NDotL * 0.5 + 0.5;
NDotL = NDotL * NDotL;
}
return NDotL;
}
inline float4 PADStudioBlendRow(float4 mat1, float4 mat2, float4 mat3, float3 weights) {
weights[2] = 1 - (weights[0] + weights[1]);

float4 blendMatrix = mat1 * weights[0] + mat2 * weights[1] + mat3 * weights[2];
return blendMatrix;
}
inline float3 PADStudioSpecular(float3 vWorldNormal, float3 vLightDir, float fSpecularExponent, float3 vEyeDir, float3 color) {
float3 vReflect = 2.0f * vWorldNormal * dot( vWorldNormal , vEyeDir ) - vEyeDir;
float LdotR = saturate(dot( vReflect, vLightDir ));
float3 specularLighting = float3(pow( LdotR, fSpecularExponent ));
specularLighting *= saturate(dot( vWorldNormal, vLightDir ));
specularLighting *= color;
return specularLighting;
}
inline float PADStudioRimFresnel( const float3 vNormal, const float3 vEyeDir )
{
float fresnel = saturate( 1 - dot( vNormal, vEyeDir ) );
fresnel = fresnel * fresnel;
return fresnel * fresnel;
}
inline float PADStudioFresnel( const float3 vNormal, const float3 vEyeDir, float3 vRanges )
{







float f = saturate( 1 - dot( vNormal, vEyeDir ) );
f = f*f - 0.5;
return vRanges.y + (f >= 0.0 ? vRanges.z : vRanges.x) * f;
}
inline float3 PADShadowBlend(float s0, float s1, float s2, float s3, float s4, float fade, float3 g_ShadowColor, float fogFactor) {
float shadowCoverage = (s0 + s1 + s2 + s3 + s4) * 0.2f;


shadowCoverage = saturate( shadowCoverage - fade );
float3 result = shadowCoverage*g_ShadowColor - shadowCoverage;
result = 1.0f + result;
result.rgb = 1.0f - ( ( 1.0f - result.rgb ) * pow( ( 1.0f - fogFactor ), 4.0f ) );
return result;
}
inline float3 PADPhongTint(float4 baseColor, float4 vSpecExpMap, float3 g_SpecularTint) {
float3 vSpecularTint = mix( float3(1.0f), baseColor.rgb, vSpecExpMap.g );
vSpecularTint = (g_SpecularTint.r >= 0.0) ? g_SpecularTint.rgb : vSpecularTint;
return vSpecularTint;
}
inline float3 PADBlendTint(float4 baseColor, float3 g_DiffuseModulation, float g_fTintReplacementControl) {
float3 albedo = baseColor.rgb;
float3 tintedColor = albedo * g_DiffuseModulation.rgb;
tintedColor = mix(tintedColor, g_DiffuseModulation.rgb, g_fTintReplacementControl);
albedo = mix(albedo, tintedColor, baseColor.a);
return albedo;
}
inline float3 PADSelfIllum(float3 diffuseComponent, float3 g_SelfIllumTint, float3 albedo, float3 vSelfIllumMask) {
diffuseComponent = mix( diffuseComponent, g_SelfIllumTint * albedo, vSelfIllumMask );
return diffuseComponent;
}
inline float3 PADSelfIllumFresnel(float3 diffuseComponent, float4 baseColor, float3 albedo, float3 vVertexNormal, float3 vEyeDir, float4 g_SelfIllumScaleBiasExpBrightness, float3 g_SelfIllumTint_and_DetailBlendFactor) {
float flSelfIllumFresnel = ( pow( saturate( dot( vVertexNormal.xyz, vEyeDir.xyz ) ), g_SelfIllumScaleBiasExpBrightness.z ) * g_SelfIllumScaleBiasExpBrightness.x ) + g_SelfIllumScaleBiasExpBrightness.y;
diffuseComponent = mix( diffuseComponent, g_SelfIllumTint_and_DetailBlendFactor.rgb * albedo * g_SelfIllumScaleBiasExpBrightness.w, baseColor.a * saturate( flSelfIllumFresnel ) );
return diffuseComponent;
}
inline float3 PADEnvMapAdjust(float3 specularLighting, float g_EnvmapContrast_ShadowTweaks, float g_EnvmapSaturation) {
float3 specularLightingSquared = specularLighting * specularLighting;
specularLighting = mix( specularLighting, specularLightingSquared, g_EnvmapContrast_ShadowTweaks );
float3 greyScale = float3(dot( specularLighting, float3{0.299f, 0.587f, 0.114f} ));
specularLighting = mix( greyScale, specularLighting, g_EnvmapSaturation );
return specularLighting;
}
inline float3 PADBumpedLight(float3 vNormal, bool selfShadowed, float3 lightmapColor1, float3 lightmapColor2, float3 lightmapColor3, float3 detailScale, bool linearWeights) {
#define OO_SQRT_3 0.57735025882720947f
const float3 bumpBasis[3] = {
float3{ 0.81649661064147949f, 0.0f, OO_SQRT_3 },
float3{  -0.40824833512306213f, 0.70710676908493042f, OO_SQRT_3 },
float3{  -0.40824821591377258f, -0.7071068286895752f, OO_SQRT_3 }
};
#undef OO_SQRT_3
float3 diffuseLighting;
if (selfShadowed) {
diffuseLighting = vNormal.x * lightmapColor1 +
vNormal.y * lightmapColor2 +
vNormal.z * lightmapColor3;
return diffuseLighting;
}
float3 dp;
dp.x = saturate( dot( vNormal, bumpBasis[0] ) );
dp.y = saturate( dot( vNormal, bumpBasis[1] ) );
dp.z = saturate( dot( vNormal, bumpBasis[2] ) );
// WorldTwoTextureBlend uses the first power of the clamped basis weights.
if (!linearWeights) dp *= dp;
dp *= detailScale;
diffuseLighting = dp.x * lightmapColor1 +
dp.y * lightmapColor2 +
dp.z * lightmapColor3;
float sum = dot( dp, float3(1.0f) );
return diffuseLighting / max(sum,0.000001f);
}
inline float3 PADBumpMask(float3 vNormal1, float3 vNormal2, float4 vNormalMask) {
if (dot(vNormal1+vNormal2,vNormal1+vNormal2)<1e-12f) return vNormalMask.xyz;
float3 vNormal = normalize( vNormal1.xyz + vNormal2.xyz );
return mix( vNormalMask.xyz, vNormal.xyz, vNormalMask.a );
}
inline float PADWarpCoordinate(float3 diffuseLighting) {
float len=0.5f*sqrt(dot(diffuseLighting,diffuseLighting));
return len;
}
inline float3 PADSeamlessWeights(float3 worldNormal) {
float3 vNormal=normalize( worldNormal );
return vNormal * vNormal;
}
inline float4 PADSeamlessBlend(float3 vWeights, float4 sx, float4 sy, float4 sz) {
float4 vResultBase=float4(0.0f);
vResultBase  += vWeights.x * sx;
vResultBase  += vWeights.y * sy;
vResultBase  += vWeights.z * sz;
return vResultBase;
}
inline float3 PADSSBumpNormal(float3 vNormal) {
#define OO_SQRT_3 0.57735025882720947f
const float3 bumpBasis[3] = {
float3{ 0.81649661064147949f, 0.0f, OO_SQRT_3 },
float3{  -0.40824833512306213f, 0.70710676908493042f, OO_SQRT_3 },
float3{  -0.40824821591377258f, -0.7071068286895752f, OO_SQRT_3 }
};
#undef OO_SQRT_3
return normalize( bumpBasis[0]*vNormal.x + bumpBasis[1]*vNormal.y + bumpBasis[2]*vNormal.z);
}
inline float3 PADWorldReflection(float3 specularLighting, float3 specularFactor, float3 g_EnvmapTint, float g_EnvmapContrast, float g_EnvmapSaturation, float g_FresnelReflection, float3 worldSpaceNormal, float3 worldVertToEyeVector, bool fancy) {
float g_OneMinusFresnelReflection=1.0f-g_FresnelReflection;
float3 eyeVect = normalize(worldVertToEyeVector);
float fresnel = max(0.0f,1.0f-dot(worldSpaceNormal,eyeVect));
fresnel = pow( fresnel, 5.0f );
fresnel = fresnel * g_OneMinusFresnelReflection + g_FresnelReflection;
specularLighting *= specularFactor;

specularLighting *= g_EnvmapTint;
if (!fancy) {
float3 specularLightingSquared = specularLighting * specularLighting;
specularLighting = mix( specularLighting, specularLightingSquared, g_EnvmapContrast );
float greyScale = dot( specularLighting, float3{0.299f,0.587f,0.114f} );
specularLighting = mix( float3(greyScale), specularLighting, g_EnvmapSaturation );
}
specularLighting *= fresnel;
return specularLighting;
}
inline float3 PADFlashlightTap(int i) {
const float3 taps[9]={
float3{1.0f,1.0f,1.0f/9.0f},
float3{-1.0f,1.0f,1.0f/9.0f},
float3{1.0f,-1.0f,1.0f/9.0f},
float3{-1.0f,-1.0f,1.0f/9.0f},
float3{1.0f,0.0f,1.0f/9.0f},
float3{-1.0f,0.0f,1.0f/9.0f},
float3{0.0f,-1.0f,1.0f/9.0f},
float3{0.0f,-1.0f,1.0f/9.0f},
float3{0.0f,0.0f,1.0f/9.0f}
};
return taps[i];
}
inline float RemapValClamped( float val, float A, float B, float C, float D)
{
float cVal = (val - A) / (B - A);
cVal = saturate( cVal );

return C + (D - C) * cVal;
}
inline float3 PADFlashlightLighting(float3 flashlightPos, float3 worldPos, float3 worldNormal, bool bHasNormal, float farZ, float3 attenuationFactors, float3 flashlightColor, float flShadow, float shadowAtten) {
float3 delta = flashlightPos - worldPos;
float3 L = normalize( delta );
float distSquared = dot( delta, delta );
float dist = sqrt( distSquared );

float endFalloffFactor = RemapValClamped( dist, farZ, 0.6f * farZ, 0.0f, 1.0f );


float fAtten = saturate( dot( attenuationFactors, float3{1.0f, 1.0f/dist, 1.0f/distSquared} ) );
float flAttenuated = mix( flShadow, 1.0f, shadowAtten );
flShadow = saturate( mix( flAttenuated, flShadow, fAtten ) );
flashlightColor *= flShadow;
float3 diffuseLighting = float3(fAtten);

float flLDotWorldNormal;
if ( bHasNormal )
{
flLDotWorldNormal = dot( L.xyz, worldNormal.xyz );
}
else
{
flLDotWorldNormal = 1.0f;
}
diffuseLighting *= saturate( flLDotWorldNormal );
diffuseLighting *= flashlightColor;
diffuseLighting *= endFalloffFactor;

return diffuseLighting;
}
inline float PADFlashlightSpecular(float3 vWorldNormal, float3 vLightDir, float fSpecularExponent, float3 vEyeDir) {
float3 vReflect = 2.0f * vWorldNormal * dot( vWorldNormal , vEyeDir ) - vEyeDir;
float vSpecular = saturate(dot( vReflect, vLightDir ));
vSpecular = pow( vSpecular, fSpecularExponent );
return vSpecular;
}
inline float PADFlashlightSSBump(float3 vSSBumpVector, float3 tangentPosToLightVector) {
#define OO_SQRT_3 0.57735025882720947f
const float3 bumpBasis[3] = {
float3{ 0.81649661064147949f, 0.0f, OO_SQRT_3 },
float3{  -0.40824833512306213f, 0.70710676908493042f, OO_SQRT_3 },
float3{  -0.40824821591377258f, -0.7071068286895752f, OO_SQRT_3 }
};
#undef OO_SQRT_3
float nDotL = saturate( vSSBumpVector.x*dot( tangentPosToLightVector, bumpBasis[0]) +
vSSBumpVector.y*dot( tangentPosToLightVector, bumpBasis[1]) +
vSSBumpVector.z*dot( tangentPosToLightVector, bumpBasis[2]) );
return nDotL;
}
inline float4 PADGlassUV(float4 vProjPos) {
float2 vReflectPos;
vReflectPos.x = -vProjPos.x;
vReflectPos.y = -vProjPos.y;
vReflectPos = (vReflectPos + vProjPos.w) * 0.5f;
float2 vRefractPos;
vRefractPos.x = vProjPos.x;
vRefractPos.y = -vProjPos.y;
vRefractPos = (vRefractPos + vProjPos.w) * 0.5f;
float4 uv; uv.xy = vReflectPos; uv.zw = vRefractPos; return uv / vProjPos.w;
}
inline float3 PADReflectiveGlass(float3 vReflectColor, float3 vRefractColor, float3 vReflectTint, float3 vRefractTint, float3 vEyeVect, float3 vNormal, float3 g_FresnelConstants) {
vReflectColor *= vReflectTint;
vRefractColor *= vRefractTint;
float fNdotV = saturate( dot( vEyeVect, vNormal ) );
float fFresnelScalar = g_FresnelConstants.x * (g_FresnelConstants.y == 0.0f ? 1.0f : pow( 1.0f - fNdotV, g_FresnelConstants.y )) + g_FresnelConstants.z;
float3 result = mix( vRefractColor, vReflectColor, fFresnelScalar );
return result;
}
inline float4 PADGlassOffset(float3 vNormal,float4 vNormalSample,float4 reflectRefractScale) {
float4 vN;
vN.xy = vNormal.xy;
vN.z = vNormal.x;
vN.w = vNormal.y;
float4 vDependentTexCoords = vN * vNormalSample.a * reflectRefractScale;
return vDependentTexCoords;
}
inline float3 PADGlassLayers(bool g_bReflect, bool g_bRefract, bool hasBase, float3 vReflectColor, float3 vRefractColor, float3 fresnelMix, float3 flMask, float3 diffuseComponent) {
float3 result;
if( g_bReflect && g_bRefract )
{
result = fresnelMix * flMask;
if (hasBase) {
result += diffuseComponent;

}
}
else if( g_bReflect )
{
if (hasBase) {
result = diffuseComponent + vReflectColor * flMask;

} else {
result = vReflectColor;
}
}
else if( g_bRefract )
{
if (hasBase) {
result = diffuseComponent + vRefractColor * flMask;

} else {
result = vRefractColor;
}
}
else
{
if (hasBase) {
result = diffuseComponent;

} else {
result = float3(0.0f);
}
}
return result;
}
inline float PADSkinWarpCoordinate(float3 worldNormal,float3 lightDir,bool bHalfLambert) {
const bool bDoLightingWarp=true;
float fResult;

float NDotL = dot( worldNormal, lightDir );

if ( bHalfLambert )
{
fResult = saturate(NDotL * 0.5f + 0.5f);

if ( !bDoLightingWarp )
{
fResult *= fResult;
}
}
else
{
fResult = saturate( NDotL );
}
return fResult;
}
inline float PADSkinEnvironment(float baseAlpha,float fSpecMask,float normalAlpha,float g_fInvertPhongMask,bool glow,float useFresnel,float fFresnelRanges) {
float fEnvMapMask;
if (glow) {
fEnvMapMask = mix( baseAlpha, g_fInvertPhongMask, normalAlpha );
} else {
fEnvMapMask = mix( baseAlpha, fSpecMask, normalAlpha );
}
return mix(1.0f, fFresnelRanges, useFresnel) *
mix(fEnvMapMask, 1-fEnvMapMask, g_fInvertPhongMask);
}
inline float PADRamp(float a,float b,float x) {
if (a==b) return x>=a ? 1.0f : 0.0f;
float t=saturate((x-a)/(b-a)); return t*t*(3.0f-2.0f*t);
}
inline float4 PADLMEdge(float4 baseColor,float4 limits,float4 color,float4 edge) {
if (edge.z==0 && edge.w==0) return baseColor;
float distAlphaMask = baseColor.a;

if (edge.z>0.5f) {
if ( ( distAlphaMask >= limits.x ) &&
( distAlphaMask <= limits.w ) )
{
float oFactor=1.0;
if ( distAlphaMask <= limits.y )
{
oFactor=PADRamp( limits.x, limits.y, distAlphaMask );
}
else
{
oFactor=PADRamp( limits.w, limits.z, distAlphaMask );
}
baseColor = mix( baseColor, color, oFactor );
}
}
if (edge.w>0.5f) {
baseColor.a *= PADRamp( edge.y, edge.x, distAlphaMask );
} else {
baseColor.a *= distAlphaMask >= 0.5f ? 1.0f : 0.0f;
}
return baseColor;
}
inline float4 PADLMTint(float4 sampled,float4 g_DetailTint) {
return g_DetailTint * sampled;
}
inline float3 PADEnvMaskEmission(float3 diffuseComponent,float3 albedo,float3 g_SelfIllumTint,float4 envmapMaskTexel) {
float3 selfIllumComponent = g_SelfIllumTint * albedo;
float Adj_Alpha=8*envmapMaskTexel.a;
diffuseComponent=( max( 0.0f, 1.0f-Adj_Alpha ) * diffuseComponent) + Adj_Alpha * selfIllumComponent;
return diffuseComponent;
}
inline float4 PADVertexDetail(float4 detailColor,float3 g_DetailTint) {
detailColor.rgb *= g_DetailTint;
return detailColor;
}

"""#
}
